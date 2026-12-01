//! 🔞ASMRHoney（asmrhoney.com，成人 ASMR 音频/视频站，HTML 抓取型）。
//!
//! 照搬 py 原文（火蚁 audio_spiders/asmrhoney.py，火蚁侧全链验过）：
//! 站名 py getName 为 "ASMRHoney"，本站为成人站、按成人站口径带
//! 🔞。固定 6 分类（音频/ASMR视频/Sensual ASMR/Ear Licking ASMR/
//! Adult ASMR/创作者）；分类页与创作者页都是整页 HTML 正则抓卡片
//! （无分页，pagecount 恒 1）；卡片分专辑 album:slug 与短片
//! clip:slug 两型，封面跳过创作者头像/封面图、缺图时按 CDN 规则拼
//! cover.jpg；「创作者」分类下钻：卡片 id 为 creator:slug（folder），
//! catalog 收到 creator: 前缀时抓该创作者页的卡片。详情：专辑解析
//! 页内 ld+json 的 CollectionPage（mainEntity 曲目 contentUrl），
//! 无曲目时正则兜底抓 cdn mp3 去重排序、曲名取路径倒数第二段；短片
//! 解析 VideoObject 的 contentUrl，无则正则兜底抓 cdn mp4（排除
//! 480p）取第一条，分集只有「正片」一条，条目含 MP4 视频短片、取流
//! 与音频同路回直链＋头。搜索无独立接口：抓音频与 ASMR视频两分类
//! 页、按标题/备注/id 子串过滤（大小写不敏感）。取流即分集 id 本身
//! （直链），parse=0 加 UA + Referer。
//!
//! 与原版差异：①py _get 带实例级页面缓存与 3 次重试，核心不缓存、
//! 只发一次请求；②py 短片取不到播放地址时仍产出一条空地址分集，
//! 核心改为直接报错（不产出空分集）；③py _cards 里对 tracks 数的
//! 正则只算不用（备注实际只用创作者名），未移植该死代码；④py 的
//! _iso_dur 全文未被调用，未移植；⑤py homeVideoContent（首页取
//! ASMR视频前 24 卡）核心无对应入口，未移植。

use once_cell::sync::Lazy;
use regex::Regex;
use serde_json::{json, Value};

use crate::endpoints::drama::{category_json, client, episode_json, item_json};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://asmrhoney.com";
const UA: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36";

const CATS: [(&str, &str); 6] = [
    ("audio", "音频"),
    ("asmr", "ASMR视频"),
    ("sensual-asmr", "Sensual ASMR"),
    ("ear-licking-asmr", "Ear Licking ASMR"),
    ("adult-asmr", "Adult ASMR"),
    ("creators", "创作者"),
];

static CARD_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"(?s)<a[^>]+href="(/(?:audio/album|clip)/[^"/]+/)"[^>]*>(.*?)</a>"#).unwrap()
});
static H3_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<h3[^>]*>(.*?)</h3>").unwrap());
static IMG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r#"<img[^>]+src="([^"]+)""#).unwrap());
static CREATOR_NAME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"class="creator-name"[^>]*>([^<]+)<"#).unwrap());
static P_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<p>([^<]+)</p>").unwrap());
static CREATOR_CARD_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"(?s)<a[^>]+href="/creator/([^"/]+)/[^"]*"[^>]*>(.*?)</a>"#).unwrap()
});
static H23_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<h[23][^>]*>(.*?)</h[23]>").unwrap());
static LDJSON_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)<script type="application/ld\+json">(.*?)</script>"#).unwrap());
static MP3_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"https://cdn\.asmrhoney\.com/audio/[^"]+\.mp3"#).unwrap());
static MP4_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"https://cdn\.asmrhoney\.com/clips/[^"]+\.mp4"#).unwrap());
static TAG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<[^>]+>").unwrap());
static WS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s+").unwrap());

/// py _clean：去标签为单空格、解四个实体、折叠空白。
fn clean(text: &str) -> String {
    let no_tag = TAG_RE.replace_all(text, " ");
    let unescaped = no_tag
        .replace("&amp;", "&")
        .replace("&#39;", "'")
        .replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">");
    WS_RE.replace_all(&unescaped, " ").trim().to_string()
}

async fn get_text(url: &str) -> ApiResult<String> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Accept", "*/*")
        .header("Connection", "close")
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!("ASMRHoney请求 HTTP {status}")));
    }
    resp.text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))
}

/// py _cards：专辑/短片卡片（kind:slug 去重）。
fn cards(html: &str) -> Vec<Value> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for cap in CARD_RE.captures_iter(html) {
        let path = cap[1].to_string();
        let block = &cap[2];
        let slug = path
            .trim_end_matches('/')
            .rsplit('/')
            .next()
            .unwrap_or("")
            .to_string();
        let kind = if path.starts_with("/audio/album/") {
            "album"
        } else {
            "clip"
        };
        let key = format!("{kind}:{slug}");
        if !seen.insert(key.clone()) {
            continue;
        }
        let title = H3_RE
            .captures(block)
            .map(|c| clean(&c[1]))
            .filter(|t| !t.is_empty())
            .unwrap_or_else(|| slug.clone());
        let mut pic = String::new();
        for img in IMG_RE.captures_iter(block) {
            let src = img[1].to_string();
            if src.contains("creator-avatars") || src.contains("creator-covers") {
                continue;
            }
            pic = src;
            break;
        }
        if pic.is_empty() {
            pic = if kind == "album" {
                format!("https://cdn.asmrhoney.com/audio-albums/{slug}/cover.jpg")
            } else {
                format!("https://cdn.asmrhoney.com/clips/{slug}/cover.jpg")
            };
        }
        let creator = CREATOR_NAME_RE
            .captures(block)
            .map(|c| clean(&c[1]))
            .or_else(|| P_RE.captures(block).map(|c| clean(&c[1])))
            .unwrap_or_default();
        out.push(item_json(&key, &title, &pic, &creator));
    }
    out
}

async fn section_items(tid: &str) -> ApiResult<Vec<Value>> {
    let html = get_text(&format!("{HOST}/{tid}/")).await?;
    Ok(cards(&html))
}

/// py _creator_items。
fn creator_items(html: &str) -> Vec<Value> {
    let mut out = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for cap in CREATOR_CARD_RE.captures_iter(html) {
        let slug = cap[1].to_string();
        if !seen.insert(slug.clone()) {
            continue;
        }
        let block = &cap[2];
        let name = H23_RE
            .captures(block)
            .map(|c| clean(&c[1]))
            .filter(|t| !t.is_empty())
            .unwrap_or_else(|| slug.clone());
        let pic = IMG_RE
            .captures(block)
            .map(|c| c[1].to_string())
            .unwrap_or_default();
        out.push(item_json(&format!("creator:{slug}"), &name, &pic, ""));
    }
    out
}

/// py _ld_json。
fn ld_json(html: &str) -> Vec<Value> {
    LDJSON_RE
        .captures_iter(html)
        .filter_map(|c| serde_json::from_str::<Value>(&c[1]).ok())
        .collect()
}

fn text_field(v: &Value, key: &str) -> String {
    match v.get(key) {
        Some(Value::String(s)) => s.clone(),
        _ => String::new(),
    }
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATS.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, _page: i64) -> ApiResult<Value> {
    let items = if let Some(slug) = category_id.strip_prefix("creator:") {
        let html = get_text(&format!("{HOST}/creator/{slug}/")).await?;
        cards(&html)
    } else if category_id == "creators" {
        let html = get_text(&format!("{HOST}/creators/")).await?;
        creator_items(&html)
    } else {
        section_items(category_id).await?
    };
    Ok(json!({"items": items, "has_more": false}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    let (kind, slug) = match series_id.split_once(':') {
        Some((k, s)) => (k, s),
        None => ("", series_id),
    };
    if kind == "album" {
        let html = get_text(&format!("{HOST}/audio/album/{slug}/")).await?;
        let mut title = slug.to_string();
        let mut pic = String::new();
        let mut desc = String::new();
        let mut tracks: Vec<(String, String)> = Vec::new();
        for doc in ld_json(&html) {
            if text_field(&doc, "@type") != "CollectionPage" {
                continue;
            }
            let name = text_field(&doc, "name");
            if !name.is_empty() {
                title = name;
            }
            pic = text_field(&doc, "image");
            desc = text_field(&doc, "description");
            if let Some(elements) = doc
                .get("mainEntity")
                .and_then(|m| m.get("itemListElement"))
                .and_then(|v| v.as_array())
            {
                for el in elements {
                    let item = el.get("item").cloned().unwrap_or(Value::Null);
                    let nm = text_field(&item, "name")
                        .replace('#', "_")
                        .replace('$', "_");
                    let cu = text_field(&item, "contentUrl");
                    if !cu.is_empty() {
                        tracks.push((nm, cu));
                    }
                }
            }
        }
        if tracks.is_empty() {
            let mut urls: Vec<String> = MP3_RE
                .find_iter(&html)
                .map(|m| m.as_str().to_string())
                .collect::<std::collections::HashSet<_>>()
                .into_iter()
                .collect();
            urls.sort();
            for cu in urls {
                let parts: Vec<&str> = cu.rsplitn(3, '/').collect();
                let nm = if parts.len() >= 2 {
                    parts[1].to_string()
                } else {
                    String::new()
                };
                tracks.push((nm, cu));
            }
        }
        let cover = if pic.is_empty() {
            format!("https://cdn.asmrhoney.com/audio-albums/{slug}/cover.jpg")
        } else {
            pic
        };
        let remarks = if tracks.is_empty() {
            String::new()
        } else {
            format!("{}轨", tracks.len())
        };
        let episodes: Vec<Value> = tracks
            .iter()
            .map(|(nm, cu)| episode_json(cu, nm, series_id))
            .collect();
        return Ok(json!({
            "id": series_id,
            "title": clean(&title),
            "cover": cover,
            "synopsis": clean(&desc),
            "extra": {"remarks": remarks},
            "episodes": episodes,
        }));
    }
    // py 原文：非 album 一律走短片分支（/clip/{slug}/）。
    let html = get_text(&format!("{HOST}/clip/{slug}/")).await?;
    let mut title = slug.to_string();
    let mut pic = String::new();
    let mut play = String::new();
    for doc in ld_json(&html) {
        if text_field(&doc, "@type") != "VideoObject" {
            continue;
        }
        let name = text_field(&doc, "name");
        if !name.is_empty() {
            title = name;
        }
        play = text_field(&doc, "contentUrl");
        pic = text_field(&doc, "thumbnailUrl");
        if pic.is_empty() {
            pic = text_field(&doc, "image");
        }
    }
    if play.is_empty() {
        let mut urls: Vec<String> = MP4_RE
            .find_iter(&html)
            .map(|m| m.as_str().to_string())
            .filter(|u| !u.contains("480p"))
            .collect::<std::collections::HashSet<_>>()
            .into_iter()
            .collect();
        urls.sort();
        play = urls.into_iter().next().unwrap_or_default();
    }
    if play.is_empty() {
        return Err(ApiError::Internal("ASMRHoney未取到播放地址".into()));
    }
    let cover = if pic.is_empty() {
        format!("https://cdn.asmrhoney.com/clips/{slug}/cover.jpg")
    } else {
        pic
    };
    Ok(json!({
        "id": series_id,
        "title": clean(&title),
        "cover": cover,
        "synopsis": "",
        "extra": {},
        "episodes": [episode_json(&play, "正片", series_id)],
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    let kw = query.trim().to_lowercase();
    let mut out = Vec::new();
    if !kw.is_empty() {
        for tid in ["audio", "asmr"] {
            if let Ok(items) = section_items(tid).await {
                for it in items {
                    let title = it
                        .get("title")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let remark = it
                        .get("remark")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let id = it
                        .get("id")
                        .and_then(|v| v.as_str())
                        .unwrap_or("")
                        .to_string();
                    let hay = format!("{title} {remark} {id}").to_lowercase();
                    if hay.contains(&kw) {
                        out.push(it);
                    }
                }
            }
        }
    }
    Ok(json!({"items": out}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：id 即直链（分集 id 已是 contentUrl），原样回。
    let mut url = video_id.trim().to_string();
    if !url.contains("://") {
        if let Some((_, after)) = url.rsplit_once('$') {
            url = after.trim().to_string();
        }
    }
    if url.is_empty() {
        return Err(ApiError::BadRequest("ASMRHoney该集没有播放地址".into()));
    }
    Ok(json!({
        "url": url,
        "header": {"User-Agent": UA, "Referer": format!("{HOST}/")},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_strips_tags_and_entities() {
        assert_eq!(clean("<b>A</b>  &amp; B&#39;s"), "A & B's");
        assert_eq!(clean("  x\n y\t"), "x y");
        assert_eq!(clean(""), "");
    }

    #[test]
    fn cards_parse_album_and_clip() {
        let html = r#"<a href="/audio/album/abc/"><h3>标题一</h3><img src="https://cdn.asmrhoney.com/x.jpg"><span class="creator-name">作者甲</span></a>
<a href="/clip/def/"><h3>片二</h3><img src="https://cdn.asmrhoney.com/creator-avatars/a.jpg"><img src="https://cdn.asmrhoney.com/c.jpg"></a>
<a href="/audio/album/abc/"><h3>重复</h3></a>"#;
        let items = cards(html);
        assert_eq!(items.len(), 2);
        assert_eq!(items[0]["id"], "album:abc");
        assert_eq!(items[0]["title"], "标题一");
        assert_eq!(items[0]["remark"], "作者甲");
        assert_eq!(items[1]["id"], "clip:def");
        assert_eq!(items[1]["cover"], "https://cdn.asmrhoney.com/c.jpg");
    }

    #[test]
    fn cards_cover_fallback() {
        let html = r#"<a href="/clip/zzz/"><p>某人</p></a>"#;
        let items = cards(html);
        assert_eq!(items.len(), 1);
        assert_eq!(
            items[0]["cover"],
            "https://cdn.asmrhoney.com/clips/zzz/cover.jpg"
        );
        assert_eq!(items[0]["remark"], "某人");
        assert_eq!(items[0]["title"], "zzz");
    }

    #[test]
    fn creator_items_parse() {
        let html =
            r#"<a href="/creator/foo/works/"><h2>作者甲</h2><img src="https://x/a.jpg"></a>"#;
        let items = creator_items(html);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["id"], "creator:foo");
        assert_eq!(items[0]["title"], "作者甲");
    }
}
