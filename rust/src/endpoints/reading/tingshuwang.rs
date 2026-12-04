//! 听书网（tingshuwang，host=https://m.tingshuwang.cc，手机站纯 HTML）。
//!
//! 对应火蚁TV Dart 原生源：`lib/content_audio.dart` 里的
//! `TingshuwangSource` 与 `parseTingshuwang*` 系列解析函数（本文件逐
//! 函数对照移植，解析正则、去重顺序、章节倒序、报错文案均照 Dart
//! 原样，不改写）。请求头照 Dart 侧 `lib/content_http.dart` 的
//! `ContentHttp` 默认口径：UA 用 `contentUserAgent`（Chrome/124），
//! 无其它特殊头。
//!
//! 对应关系：
//! - `categories()` ← Dart `categories()`：GET `{host}/book/`，
//!   `parseTingshuwangCategories` 抓分类；为空报错「听书网未返回分类」。
//! - `catalog(slug, page)` ← Dart `catalog()`：page<=1 取
//!   `{host}/book/{slug}/`，否则 `{host}/book/{slug}/index_{page}.html`；
//!   卡片走 `parseTingshuwangCards`，`has_more` 照
//!   `parseTingshuwangCatalog`（本页有卡且 HTML 含下一页文件名）。
//! - `search(key)` ← Dart `search()`：Dart 口径 page>1 回空、核心
//!   search 无页码，固定取第 1 页 GET `{host}/so/{urlencode(key)}/`，
//!   卡片解析同目录。
//! - `detail(slug)` ← Dart `detail()`：GET `{host}/book/{slug}/`，
//!   `parseTingshuwangDetail`；章节为空报错「该书暂无章节」；章节
//!   列表照 Dart 最后整体倒序（`chapters.reversed`）。
//! - `play(chapterUrl)` ← Dart `audioTrack()`：GET 章节页，
//!   `parseTingshuwangAudioUrl` 取 `videourl:'...'`；取不到报错
//!   「该章节未找到音频地址」。
//!
//! 字段取舍（核心契约）：Dart 卡片还带 author/intro，核心卡片契约
//! 只有 id/title/cover/remark，故 catalog/search 只出这四项；author
//! 只在 detail 的 extra 里出，intro 只作 detail 的 synopsis。
//!
//! 实体解码覆盖登记：本地 `html_unescape` 处理具名实体
//! `&amp;`、`&lt;`、`&gt;`、`&quot;`、`&#39;`、`&apos;`、`&nbsp;`
//! （与 Dart `htmlUnescape` 的清单一致，`&nbsp;` 解为空格）外加
//! 十进制数字实体 `&#NNN;`；十六进制实体与其它具名实体不解、原样
//! 保留。单趟扫描，不做二次解码（`&amp;lt;` 解成 `&lt;` 为止，
//! 与 Dart 多趟 replaceAll 的结果一致）。

use std::collections::HashSet;

use once_cell::sync::Lazy;
use regex::Regex;
use serde_json::{json, Value};

use crate::endpoints::drama::{category_json, client, episode_json, item_json};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://m.tingshuwang.cc";
/// 照 Dart `contentUserAgent`（content_http.dart）。
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";

// Dart 的 \d 只认 ASCII 数字，下面正则里一律写 [0-9] 对齐。
static CATEGORY_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"href="/book/([a-z]+)/"[^>]*data-cid="[0-9]+"[^>]*title="([^"]+)""#).unwrap()
});
static CARD_LINK_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"href="/book/([A-Za-z0-9]+)/" class="full-link" title="([^"]+)""#).unwrap()
});
static CARD_IMG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r#"<img src="([^"]+)""#).unwrap());
static LATEST_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"<em>([^<]*第[0-9]+集[^<]*)</em>").unwrap());
static STATUS_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"<em class="(?:finished|serial)">([^<]+)</em>"#).unwrap());
static DETAIL_TITLE_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<title>([^<]+)有声小说").unwrap());
static DETAIL_AUTHOR_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"作者：([^-<]+)").unwrap());
static DETAIL_COVER_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"<img src="([^"]*d/file/cover[^"]*)""#).unwrap());
static DETAIL_INTRO_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)<div class="book-intr[^"]*">(.*?)</div>"#).unwrap());
static CHAPTER_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"<a href="/book/[A-Za-z0-9]+/([0-9]+)\.html"[^>]*>([^<]+)</a>"#).unwrap()
});
static AUDIO_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"videourl:'([^']+)'").unwrap());
static TAG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<[^>]+>").unwrap());
static WS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s+").unwrap());

async fn get_text(url: &str) -> ApiResult<String> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Accept", "text/html,application/xhtml+xml,*/*")
        .header("Accept-Language", "zh-CN,zh;q=0.9")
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

/// 实体解码（覆盖范围见文件头登记）：单趟扫描，识别 `&...;` 段，
/// 具名实体与十进制数字实体才解，其余原样保留。
fn html_unescape(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut rest = text;
    while let Some(pos) = rest.find('&') {
        out.push_str(&rest[..pos]);
        let tail = &rest[pos..];
        // 实体段最长不过十来个字符，`;` 离得太远就不认。
        // 只按 ';' 的字节位置判远近，不按字节切串——'&' 后紧跟
        // 汉字时按字节切会落在字符中间 panic（2026-12-02 测试
        // 实证后修）。
        let semi = tail.find(';').filter(|&end| end <= 12);
        let decoded: Option<String> = match semi {
            Some(end) => {
                let entity = &tail[1..end];
                match entity {
                    "nbsp" => Some(" ".to_string()),
                    "lt" => Some("<".to_string()),
                    "gt" => Some(">".to_string()),
                    "quot" => Some("\"".to_string()),
                    "apos" => Some("'".to_string()),
                    "amp" => Some("&".to_string()),
                    _ => entity
                        .strip_prefix('#')
                        .filter(|digits| {
                            !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit())
                        })
                        .and_then(|digits| digits.parse::<u32>().ok())
                        .and_then(char::from_u32)
                        .map(|c| c.to_string()),
                }
            }
            None => None,
        };
        match decoded {
            Some(s) => {
                out.push_str(&s);
                rest = &tail[semi.unwrap() + 1..];
            }
            None => {
                out.push('&');
                rest = &tail[1..];
            }
        }
    }
    out.push_str(rest);
    out
}

/// 照 Dart `_stripTingshuwangTags`：去标签（换空格）→ 实体解码 →
/// 空白折叠成单个空格 → 去首尾空白。
fn strip_tags(raw: &str) -> String {
    let no_tag = TAG_RE.replace_all(raw, " ");
    let decoded = html_unescape(&no_tag);
    WS_RE.replace_all(&decoded, " ").trim().to_string()
}

/// 照 Dart `Uri.encodeComponent`：字母数字与 `-_.!~*'()` 不编码，
/// 其余按 UTF-8 字节百分号编码（空格成 %20，不是 `+`）。
fn encode_component(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for b in text.bytes() {
        match b {
            b'A'..=b'Z'
            | b'a'..=b'z'
            | b'0'..=b'9'
            | b'-'
            | b'_'
            | b'.'
            | b'!'
            | b'~'
            | b'*'
            | b'\''
            | b'('
            | b')' => out.push(b as char),
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// 照 Dart `parseTingshuwangCategories`：按 slug 去重保序。
fn parse_categories(html: &str) -> Vec<(String, String)> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for cap in CATEGORY_RE.captures_iter(html) {
        let slug = cap[1].to_string();
        let name = cap[2].trim().to_string();
        if name.is_empty() || !seen.insert(slug.clone()) {
            continue;
        }
        out.push((slug, name));
    }
    out
}

/// 一张卡片的原始字段（核心契约只用 id/title/cover/remark）。
struct Card {
    id: String,
    title: String,
    cover: String,
    remark: String,
}

/// 照 Dart `parseTingshuwangCards`：以 `<li>` 切块，块内须有
/// full-link 链接且 img src 含 `d/file/cover` 才收；按 slug 去重
/// （去重登记在标题判空之前，与 Dart 的顺序一致）。
fn parse_cards(html: &str) -> Vec<Card> {
    let mut seen: HashSet<String> = HashSet::new();
    let mut out = Vec::new();
    for block in html.split("<li>") {
        let Some(link) = CARD_LINK_RE.captures(block) else {
            continue;
        };
        let Some(cover) = CARD_IMG_RE.captures(block) else {
            continue;
        };
        if !cover[1].contains("d/file/cover") {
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
        let remark = [latest, status]
            .into_iter()
            .filter(|x| !x.is_empty())
            .collect::<Vec<_>>()
            .join(" · ");
        out.push(Card {
            id: slug,
            title,
            cover: cover[1].to_string(),
            remark,
        });
    }
    out
}

fn cards_json(html: &str) -> Vec<Value> {
    parse_cards(html)
        .iter()
        .map(|c| item_json(&c.id, &c.title, &c.cover, &c.remark))
        .collect()
}

/// 详情解析结果（章节已按 Dart 口径整体倒序）。
struct Detail {
    title: String,
    author: String,
    cover: String,
    synopsis: String,
    episodes: Vec<(String, String)>,
}

/// 照 Dart `parseTingshuwangDetail`：章节 video_id 为完整章节页
/// 地址，按 URL 去重，最后整体倒序。
fn parse_detail(html: &str, slug: &str) -> Detail {
    let title = DETAIL_TITLE_RE
        .captures(html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    let author = DETAIL_AUTHOR_RE
        .captures(html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    let cover = DETAIL_COVER_RE
        .captures(html)
        .map(|c| c[1].to_string())
        .unwrap_or_default();
    let synopsis = DETAIL_INTRO_RE
        .captures(html)
        .map(|c| strip_tags(&c[1]))
        .unwrap_or_default();
    let mut seen: HashSet<String> = HashSet::new();
    let mut episodes: Vec<(String, String)> = Vec::new();
    for cap in CHAPTER_RE.captures_iter(html) {
        let chapter_title = cap[2].trim().to_string();
        if chapter_title.is_empty() {
            continue;
        }
        let url = format!("{HOST}/book/{slug}/{}.html", &cap[1]);
        if !seen.insert(url.clone()) {
            continue;
        }
        episodes.push((url, chapter_title));
    }
    episodes.reverse();
    Detail {
        title,
        author,
        cover,
        synopsis,
        episodes,
    }
}

/// 照 Dart `parseTingshuwangAudioUrl`：http 开头原样、`//` 开头补
/// `https:`、其余拼 `https://www.tingshuwang.cc`（注意是 www 主机，
/// 不是取页用的 m 主机，照 Dart 原样）。
fn parse_audio_url(html: &str) -> ApiResult<String> {
    let url = AUDIO_RE
        .captures(html)
        .map(|c| c[1].trim().to_string())
        .unwrap_or_default();
    if url.is_empty() {
        return Err(ApiError::Internal("该章节未找到音频地址".into()));
    }
    if url.starts_with("http") {
        return Ok(url);
    }
    if let Some(rest) = url.strip_prefix("//") {
        return Ok(format!("https://{rest}"));
    }
    Ok(format!("https://www.tingshuwang.cc{url}"))
}

pub(crate) async fn categories() -> ApiResult<Value> {
    let html = get_text(&format!("{HOST}/book/")).await?;
    let cats = parse_categories(&html);
    if cats.is_empty() {
        return Err(ApiError::Internal("听书网未返回分类".into()));
    }
    Ok(
        json!({"categories": cats.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let page = if page < 1 { 1 } else { page };
    let url = if page <= 1 {
        format!("{HOST}/book/{category_id}/")
    } else {
        format!("{HOST}/book/{category_id}/index_{page}.html")
    };
    let html = get_text(&url).await?;
    let items = cards_json(&html);
    // 照 Dart parseTingshuwangCatalog：有卡且 HTML 含下一页文件名。
    let has_more = !items.is_empty() && html.contains(&format!("index_{}.html", page + 1));
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(id: &str) -> ApiResult<Value> {
    let html = get_text(&format!("{HOST}/book/{id}/")).await?;
    let parsed = parse_detail(&html, id);
    if parsed.episodes.is_empty() {
        return Err(ApiError::Internal("该书暂无章节".into()));
    }
    let count = parsed.episodes.len();
    let episodes: Vec<Value> = parsed
        .episodes
        .iter()
        .map(|(video_id, title)| episode_json(video_id, title, id))
        .collect();
    let extra = json!({
        "author": parsed.author,
        "remarks": format!("{count}集"),
    });
    Ok(json!({
        "id": id,
        "title": parsed.title,
        "cover": parsed.cover,
        "synopsis": parsed.synopsis,
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // Dart search 的 page>1 回空，核心 search 无页码，固定取第 1 页。
    let url = format!("{HOST}/so/{}/", encode_component(query));
    let html = get_text(&url).await?;
    Ok(json!({"items": cards_json(&html)}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // video_id 即 detail 给出的完整章节页地址，照 Dart 直接 GET。
    let html = get_text(video_id).await?;
    let url = parse_audio_url(&html)?;
    // Dart audioTrack 只回裸地址、无特殊头；核心按契约附 UA 与
    // Referer（本站 host），方便播放器直连时带上。
    Ok(json!({
        "url": url,
        "header": {"User-Agent": UA, "Referer": format!("{HOST}/")},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    const CATEGORY_HTML: &str = r#"<div class="nav"><a href="/book/xuanhuan/" data-cid="1" title="玄幻">玄幻</a><a href="/book/yanqing/" data-cid="2" title="言情">言情</a><a href="/book/xuanhuan/" data-cid="1" title="玄幻">玄幻</a></div>"#;

    const CARD_HTML: &str = r#"<ul><li><a href="/book/abc123/" class="full-link" title=" 斗破苍穹 "></a><img src="https://m.tingshuwang.cc/d/file/cover/abc.jpg"><em>更新至第120集</em><em class="serial">连载中</em></li><li><a href="/book/def456/" class="full-link" title="无封面书"></a><img src="https://m.tingshuwang.cc/img/ad.png"></li><li><a href="/book/abc123/" class="full-link" title="重复书"></a><img src="https://m.tingshuwang.cc/d/file/cover/dup.jpg"></li></ul><a href="/book/xuanhuan/index_2.html">下一页</a>"#;

    const DETAIL_HTML: &str = r#"<html><head><title>斗破苍穹有声小说_听书网</title></head><body><p>作者：天蚕土豆-著</p><img src="https://m.tingshuwang.cc/d/file/cover/abc.jpg"><div class="book-intro"><p>少年 &amp; 崛起&#65292;逆袭。</p></div><a href="/book/abc123/1.html">第1集</a><a href="/book/abc123/2.html">第2集</a><a href="/book/abc123/1.html">第1集</a></body></html>"#;

    #[test]
    fn categories_dedup_keep_order() {
        let cats = parse_categories(CATEGORY_HTML);
        assert_eq!(
            cats,
            vec![
                ("xuanhuan".to_string(), "玄幻".to_string()),
                ("yanqing".to_string(), "言情".to_string()),
            ]
        );
        assert!(parse_categories("<html></html>").is_empty());
    }

    #[test]
    fn cards_filter_cover_and_remark() {
        let cards = parse_cards(CARD_HTML);
        // 无 d/file/cover 的块被弃、重复 slug 只留第一条。
        assert_eq!(cards.len(), 1);
        let c = &cards[0];
        assert_eq!(c.id, "abc123");
        assert_eq!(c.title, "斗破苍穹");
        assert_eq!(c.cover, "https://m.tingshuwang.cc/d/file/cover/abc.jpg");
        assert_eq!(c.remark, "更新至第120集 · 连载中");
    }

    #[test]
    fn catalog_has_more_by_next_page_name() {
        let items = cards_json(CARD_HTML);
        assert_eq!(items.len(), 1);
        assert!(CARD_HTML.contains("index_2.html"));
        assert!(!CARD_HTML.contains("index_3.html"));
    }

    #[test]
    fn detail_fields_and_chapters_reversed() {
        let d = parse_detail(DETAIL_HTML, "abc123");
        assert_eq!(d.title, "斗破苍穹");
        assert_eq!(d.author, "天蚕土豆");
        assert_eq!(d.cover, "https://m.tingshuwang.cc/d/file/cover/abc.jpg");
        assert_eq!(d.synopsis, "少年 & 崛起，逆袭。");
        // 去重后整体倒序：第2集在前。
        assert_eq!(d.episodes.len(), 2);
        assert_eq!(
            d.episodes[0],
            (
                "https://m.tingshuwang.cc/book/abc123/2.html".to_string(),
                "第2集".to_string()
            )
        );
        assert_eq!(
            d.episodes[1].0,
            "https://m.tingshuwang.cc/book/abc123/1.html"
        );
    }

    #[test]
    fn audio_url_forms() {
        assert_eq!(
            parse_audio_url("videourl:'https://cdn.example.com/a.mp3'").unwrap(),
            "https://cdn.example.com/a.mp3"
        );
        assert_eq!(
            parse_audio_url("videourl:'//cdn.example.com/a.mp3'").unwrap(),
            "https://cdn.example.com/a.mp3"
        );
        assert_eq!(
            parse_audio_url("videourl:'/mp3/a.mp3'").unwrap(),
            "https://www.tingshuwang.cc/mp3/a.mp3"
        );
        let err = parse_audio_url("<html></html>").unwrap_err();
        assert!(format!("{err}").contains("该章节未找到音频地址"));
    }

    #[test]
    fn unescape_named_and_decimal() {
        assert_eq!(html_unescape("a&amp;b&lt;c&gt;"), "a&b<c>");
        assert_eq!(html_unescape("&quot;x&quot;&#39;y&apos;"), "\"x\"'y'");
        assert_eq!(html_unescape("a&nbsp;b"), "a b");
        assert_eq!(html_unescape("&#65;&#65292;"), "A，");
        // 不在覆盖范围内的实体原样保留、不二次解码。
        assert_eq!(html_unescape("&copy;&amp;lt;"), "&copy;&lt;");
        assert_eq!(strip_tags("<p>甲</p>  乙"), "甲 乙");
    }

    #[test]
    fn encode_component_matches_dart() {
        assert_eq!(
            encode_component("斗破 苍穹"),
            "%E6%96%97%E7%A0%B4%20%E8%8B%8D%E7%A9%B9"
        );
        assert_eq!(encode_component("a-b_c.d"), "a-b_c.d");
    }
}
