//! 听书网（m.tingshuwang.cc，HTML 抓取）。
//!
//! 照搬火蚁 Dart 实现 lib/content_audio.dart（TingshuwangSource 及
//! parseTingshuwang* 系列函数）：分类从 /book/ 页按
//! href="/book/<slug>/" + data-cid + title 正则解析、按 slug 去重；
//! 目录页 /book/<slug>/，分页 /book/<slug>/index_N.html，has_more
//! 看当页 HTML 是否含 index_{page+1}.html 且条目非空；卡片按 <li>
//! 切块取 full-link/封面（须含 d/file/cover）/最新集/状态/作者；
//! 详情页标题取 <title>…有声小说、作者取「作者：」、简介取
//! div.book-intr，章节链接收集后整体倒序（站方正序、页面倒序展示
//! 的原文口径）；取流打开章节页取 videourl:'...'，相对地址补
//! https://www.tingshuwang.cc（注意是 www 主机，与移动站不同，
//! 原文如此）；搜索走 /so/<url编码词>/，只一页。
//!
//! 与 Dart 原版的差异：
//! - Dart ContentBook 卡片的 author/intro 核心卡片形状没有对应
//!   位，目录卡只保留 remarks（最新集 · 状态）进 remark；详情的
//!   author 进 extra、intro 进 synopsis。
//! - Dart audioTrack 不带任何头，核心 play 的 header 回空对象。
//! - Dart detail 无章节时抛「该书暂无章节」、取流无地址时抛「该
//!   章节未找到音频地址」；核心错误文案按全线口径带站名。

use once_cell::sync::Lazy;
use regex::Regex;
use serde_json::{json, Value};

use crate::endpoints::drama::{category_json, client, episode_json, item_json};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://m.tingshuwang.cc";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";

static CATEGORY_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"href="/book/([a-z]+)/"[^>]*data-cid="\d+"[^>]*title="([^"]+)""#).unwrap()
});
static CARD_LINK_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"href="/book/([A-Za-z0-9]+)/" class="full-link" title="([^"]+)""#).unwrap()
});
static IMG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r#"<img src="([^"]+)""#).unwrap());
static LATEST_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<em>([^<]*第\d+集[^<]*)</em>").unwrap());
static STATUS_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"<em class="(?:finished|serial)">([^<]+)</em>"#).unwrap());
static CARD_AUTHOR_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)class="author">.*?<a[^>]*>([^<]+)</a>"#).unwrap());
static CARD_INTRO_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)<p class="intro">(.*?)</p>"#).unwrap());
static DETAIL_TITLE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<title>([^<]+)有声小说").unwrap());
static DETAIL_AUTHOR_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"作者：([^-<]+)").unwrap());
static DETAIL_COVER_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"<img src="([^"]*d/file/cover[^"]*)""#).unwrap());
static DETAIL_INTRO_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)<div class="book-intr[^"]*">(.*?)</div>"#).unwrap());
static CHAPTER_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"<a href="/book/[A-Za-z0-9]+/(\d+)\.html"[^>]*>([^<]+)</a>"#).unwrap()
});
static AUDIO_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"videourl:'([^']+)'").unwrap());
static TAG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<[^>]+>").unwrap());
static WS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s+").unwrap());

/// Dart content_crypto.dart 的 htmlUnescape 等价实现（&amp; 最后替
/// 换，顺序与原文一致）。
fn html_unescape(text: &str) -> String {
    text.replace("&nbsp;", " ")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&amp;", "&")
}

/// Dart _stripTingshuwangTags：去标签成空格 → 反转义 → 折叠空白 →
/// 去首尾空白。
fn strip_tags(s: &str) -> String {
    let no_tags = TAG_RE.replace_all(s, " ");
    let unescaped = html_unescape(&no_tags);
    WS_RE.replace_all(&unescaped, " ").trim().to_string()
}

/// Dart Uri.encodeComponent：保留 A-Za-z0-9 与 -_.!~*'()，其余按
/// UTF-8 字节 %XX 大写编码。
fn encode_component(s: &str) -> String {
    let mut out = String::new();
    for &b in s.as_bytes() {
        let c = b as char;
        if c.is_ascii_alphanumeric() || "-_.!~*'()".contains(c) {
            out.push(c);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

async fn request_text(url: &str) -> ApiResult<String> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!("听书网请求 HTTP {status}")));
    }
    resp.text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))
}

/// Dart parseTingshuwangCards：按 <li> 切块逐块解析，slug 去重，
/// 封面必须含 d/file/cover。
fn parse_cards(html: &str) -> Vec<Value> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for block in html.split("<li>") {
        let Some(link) = CARD_LINK_RE.captures(block) else {
            continue;
        };
        let Some(cover) = IMG_RE.captures(block) else {
            continue;
        };
        let cover = cover[1].to_string();
        if !cover.contains("d/file/cover") {
            continue;
        }
        let slug = link[1].to_string();
        if !seen.insert(slug.clone()) {
            continue;
        }
        let title = link[2].trim().to_string();
        if title.is_empty() {
            continue;
        }
        let latest = LATEST_RE
            .captures(block)
            .map(|c| c[1].trim().to_string())
            .unwrap_or_default();
        let status = STATUS_RE
            .captures(block)
            .map(|c| c[1].trim().to_string())
            .unwrap_or_default();
        // Dart 还解析 author 与 intro，核心卡片形状无对应位，不落卡。
        let _ = CARD_AUTHOR_RE.captures(block);
        let _ = CARD_INTRO_RE.captures(block);
        let remark = [latest, status]
            .into_iter()
            .filter(|x| !x.is_empty())
            .collect::<Vec<_>>()
            .join(" · ");
        out.push(item_json(&slug, &title, &cover, &remark));
    }
    out
}

/// Dart parseTingshuwangAudioUrl 的地址补全：http 直用、// 补
/// https:、其余相对地址补 www 主机。
fn resolve_audio_url(raw: &str) -> String {
    let url = raw.trim();
    if url.starts_with("http") {
        url.to_string()
    } else if url.starts_with("//") {
        // 照 Dart 原文 'https:$url'：// 保留，只补协议头。
        format!("https:{url}")
    } else {
        format!("https://www.tingshuwang.cc{url}")
    }
}

fn parse_audio_url(html: &str) -> ApiResult<String> {
    let url = AUDIO_RE
        .captures(html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    if url.is_empty() {
        return Err(ApiError::Internal("听书网该章节未找到音频地址".into()));
    }
    Ok(resolve_audio_url(&url))
}

pub(crate) async fn categories() -> ApiResult<Value> {
    let html = request_text(&format!("{HOST}/book/")).await?;
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for cap in CATEGORY_RE.captures_iter(&html) {
        let slug = cap[1].to_string();
        let name = cap[2].trim().to_string();
        if name.is_empty() || !seen.insert(slug.clone()) {
            continue;
        }
        out.push(category_json(&slug, &name));
    }
    if out.is_empty() {
        return Err(ApiError::Internal("听书网未返回分类".into()));
    }
    Ok(json!({"categories": out}))
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let url = if page <= 1 {
        format!("{HOST}/book/{category_id}/")
    } else {
        format!("{HOST}/book/{category_id}/index_{page}.html")
    };
    let html = request_text(&url).await?;
    let items = parse_cards(&html);
    let has_more = !items.is_empty() && html.contains(&format!("index_{}.html", page + 1));
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    let html = request_text(&format!("{HOST}/book/{series_id}/")).await?;
    let title = DETAIL_TITLE_RE
        .captures(&html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    let author = DETAIL_AUTHOR_RE
        .captures(&html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    let cover = DETAIL_COVER_RE
        .captures(&html)
        .map(|c| c[1].to_string())
        .unwrap_or_default();
    let synopsis = DETAIL_INTRO_RE
        .captures(&html)
        .map(|c| strip_tags(&c[1]))
        .unwrap_or_default();
    // 章节：收集全部链接、按完整 URL 去重，最后整体倒序（原文口径）。
    let mut episodes: Vec<Value> = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for cap in CHAPTER_RE.captures_iter(&html) {
        let num = &cap[1];
        let chapter_title = cap[2].trim().to_string();
        let url = format!("{HOST}/book/{series_id}/{num}.html");
        if chapter_title.is_empty() || !seen.insert(url.clone()) {
            continue;
        }
        episodes.push(episode_json(&url, &chapter_title, series_id));
    }
    episodes.reverse();
    if episodes.is_empty() {
        return Err(ApiError::Internal("听书网该书暂无章节".into()));
    }
    Ok(json!({
        "id": series_id,
        "title": title,
        "cover": cover,
        "synopsis": synopsis,
        "extra": {"author": author},
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // Dart 原文只取一页（page>1 直接回空），核心 search 无页码参数。
    let encoded = encode_component(query);
    let html = request_text(&format!("{HOST}/so/{encoded}/")).await?;
    Ok(json!({"items": parse_cards(&html)}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // 分集 id 就是章节页完整 URL，打开取 videourl 现取直链。
    let html = request_text(video_id).await?;
    let url = parse_audio_url(&html)?;
    Ok(json!({
        "url": url,
        "header": {},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strip_tags_and_unescape() {
        assert_eq!(
            strip_tags("<p>你好&nbsp;<b>世界</b> &amp; 大家</p>"),
            "你好 世界 & 大家"
        );
        assert_eq!(strip_tags("  多\n  空格  "), "多 空格");
        assert_eq!(html_unescape("&lt;a&gt;&quot;&#39;&apos;"), "<a>\"''");
        // &amp; 最后替换：&amp;lt; 应还原成 &lt; 而非 <。
        assert_eq!(html_unescape("&amp;lt;"), "&lt;");
    }

    #[test]
    fn encode_component_rules() {
        assert_eq!(
            encode_component("斗破苍穹"),
            "%E6%96%97%E7%A0%B4%E8%8B%8D%E7%A9%B9"
        );
        assert_eq!(encode_component("a b-c_d.e!~*'()"), "a%20b-c_d.e!~*'()");
    }

    #[test]
    fn audio_url_resolution() {
        assert_eq!(
            resolve_audio_url("https://cdn.example.com/a.mp3"),
            "https://cdn.example.com/a.mp3"
        );
        assert_eq!(
            resolve_audio_url("//cdn.example.com/a.mp3"),
            "https://cdn.example.com/a.mp3"
        );
        assert_eq!(
            resolve_audio_url("/mp3/a.mp3"),
            "https://www.tingshuwang.cc/mp3/a.mp3"
        );
        assert_eq!(
            parse_audio_url("videourl:'//cdn.example.com/x.mp3'").unwrap(),
            "https://cdn.example.com/x.mp3"
        );
        assert!(parse_audio_url("no audio here").is_err());
    }

    #[test]
    fn card_parsing() {
        let html = r#"<ul><li><a href="/book/abc123/" class="full-link" title="斗破苍穹"><img src="https://m.tingshuwang.cc/d/file/cover/1.jpg"></a><em>更新到第1200集</em><em class="serial">连载中</em></li><li><a href="/book/nope/" class="full-link" title="无封面"><img src="https://x/other.jpg"></a></li></ul>"#;
        let items = parse_cards(html);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["id"], "abc123");
        assert_eq!(items[0]["title"], "斗破苍穹");
        assert_eq!(items[0]["remark"], "更新到第1200集 · 连载中");
    }

    #[test]
    fn category_parsing() {
        let html = r#"<a href="/book/xuanhuan/" data-cid="1" title="玄幻小说">x</a><a href="/book/xuanhuan/" data-cid="1" title="玄幻小说">y</a><a href="/book/dushi/" data-cid="2" title="都市小说">z</a>"#;
        let mut slugs = Vec::new();
        let mut seen = std::collections::HashSet::new();
        for cap in CATEGORY_RE.captures_iter(html) {
            if seen.insert(cap[1].to_string()) {
                slugs.push(cap[1].to_string());
            }
        }
        assert_eq!(slugs, vec!["xuanhuan".to_string(), "dushi".to_string()]);
    }
}
