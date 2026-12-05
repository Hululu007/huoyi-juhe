//! ASMRHoney（asmrhoney.com，成人听书/ASMR 站）。
//!
//! 源文件：火蚁TV `assets/audio_spiders/asmrhoney.py`（Spider 类
//! ASMRHoney），本模块逐项对译其分类、目录、详情、搜索、取流逻辑：
//! - 分类＝py CATS 六对原样（audio 音频 / asmr ASMR视频 /
//!   sensual-asmr / ear-licking-asmr / adult-asmr / creators 创作者）。
//! - 目录＝分区页 HTML 正则抓卡（py `_cards`）：`<a href="/audio/album/…">`
//!   与 `<a href="/clip/…">` 块，id 为 `album:<slug>` / `clip:<slug>`；
//!   `creators` 分类抓创作者卡（id `creator:<slug>`）。py 各分类
//!   pagecount 恒 1，核心译成 has_more=false、忽略 page。
//! - 详情＝专辑页/单片页的 ld+json（CollectionPage / VideoObject），
//!   无结构化音轨时兜底正则抓 cdn 直链（mp3 去重排序 / mp4 排除 480p）。
//! - 搜索＝py 无独立接口：依次取 audio、asmr 两分区卡片，按
//!   标题+备注+id 拼串小写含 key 过滤；单分区取失败跳过不中断。
//! - 取流＝py playerContent 原样：id 即直链 URL，parse=0 带 UA 与
//!   Referer 回源站根。
//!
//! 与 py 的偏差登记：
//! 1. 缓存：py `_get` 带 Spider 实例内缓存（同 URL 只取一次），核心
//!    无状态，不做缓存，每次请求现取。
//! 2. 创作者 detail 契约适配：py 里创作者是文件夹（vod_tag=folder），
//!    下钻走 categoryContent(`creator:<slug>`)；核心阅读 UI 没有文件
//!    夹下钻（点卡只进 detail），故 detail(`creator:<slug>`) 按「该创
//!    作者全部作品的音轨聚合」实现：抓创作者页卡片，对每张卡（上限
//!    12 张）按 album/clip 逻辑取其音轨，集标题冠以作品名
//!    「<作品名> - <轨名>」以免同名轨相撞，累计上限 200 轨，单卡取
//!    轨失败跳过不中断。catalog(`creator:<slug>`) 仍照 py 走下钻
//!    列表，与 detail 聚合是两条路、并不冲突。
//! 3. py `_iso_dur` 在原文里只有定义、从未被调用（时长未进任何输
//!    出），本模块照录为纯函数备用，不改变任何输出。

use std::collections::HashSet;

use once_cell::sync::Lazy;
use regex::Regex;
use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, item_json, text_of,
};
use crate::error::{ApiError, ApiResult};

const BASE: &str = "https://asmrhoney.com";
const CDN: &str = "https://cdn.asmrhoney.com";
const UA: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Mobile Safari/537.36";

/// py CATS 六对原样。
const CATS: [(&str, &str); 6] = [
    ("audio", "音频"),
    ("asmr", "ASMR视频"),
    ("sensual-asmr", "Sensual ASMR"),
    ("ear-licking-asmr", "Ear Licking ASMR"),
    ("adult-asmr", "Adult ASMR"),
    ("creators", "创作者"),
];

static TAG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<[^>]+>").unwrap());
static WS_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"\s+").unwrap());
/// py `_cards` 主正则：专辑/单片链接块。
static CARD_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"(?s)<a[^>]+href="(/(?:audio/album|clip)/[^"/]+/)"[^>]*>(.*?)</a>"#).unwrap()
});
static H3_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<h3[^>]*>(.*?)</h3>").unwrap());
static IMG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r#"<img[^>]+src="([^"]+)""#).unwrap());
static CREATOR_NAME_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"class="creator-name"[^>]*>([^<]+)<"#).unwrap());
static P_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<p>([^<]+)</p>").unwrap());
/// py `_creator_items` 主正则：创作者链接块。
static CREATOR_CARD_RE: Lazy<Regex> = Lazy::new(|| {
    Regex::new(r#"(?s)<a[^>]+href="/creator/([^"/]+)/[^"]*"[^>]*>(.*?)</a>"#).unwrap()
});
static H23_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<h[23][^>]*>(.*?)</h[23]>").unwrap());
static H1_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"(?s)<h1[^>]*>(.*?)</h1>").unwrap());
static LDJSON_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"(?s)<script type="application/ld\+json">(.*?)</script>"#).unwrap());
static MP3_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"https://cdn\.asmrhoney\.com/audio/[^"]+\.mp3"#).unwrap());
static MP4_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r#"https://cdn\.asmrhoney\.com/clips/[^"]+\.mp4"#).unwrap());
static ISO_DUR_RE: Lazy<Regex> =
    Lazy::new(|| Regex::new(r"^PT(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?").unwrap());

/// py `_clean`：去标签（换空格）→ 实体解码（&amp; &#39; &quot;
/// &lt; &gt;，顺序照 py）→ 空白折叠去首尾。
fn clean(text: &str) -> String {
    let no_tag = TAG_RE.replace_all(text, " ");
    let decoded = no_tag
        .replace("&amp;", "&")
        .replace("&#39;", "'")
        .replace("&quot;", "\"")
        .replace("&lt;", "<")
        .replace("&gt;", ">");
    WS_RE.replace_all(&decoded, " ").trim().to_string()
}

/// py `_iso_dur`：ISO8601 时长转 `H:MM:SS` / `M:SS`（py 原文未调用，
/// 照录备用）；不匹配回空串。
fn iso_dur(iso: &str) -> String {
    let Some(cap) = ISO_DUR_RE.captures(iso) else {
        return String::new();
    };
    let part = |i: usize| -> i64 {
        cap.get(i)
            .and_then(|m| m.as_str().parse::<i64>().ok())
            .unwrap_or(0)
    };
    let (h, mi, s) = (part(1), part(2), part(3));
    if h > 0 {
        format!("{h}:{mi:02}:{s:02}")
    } else {
        format!("{mi}:{s:02}")
    }
}

/// py `_get`：GET 整页文本，UA + Accept:*/*，失败重试 3 次、短退避
/// （py 为 1<<attempt 秒：1、2、4）。py 的实例内缓存不做（见文件头
/// 偏差登记 1）。非 200 在 py 里走 HTTPError 异常同样重试，照此。
async fn get_text(url: &str) -> ApiResult<String> {
    let mut last_err: Option<ApiError> = None;
    for attempt in 0..3u32 {
        let tried = async {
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
        .await;
        match tried {
            Ok(data) => return Ok(data),
            Err(e) => {
                last_err = Some(e);
                if attempt < 2 {
                    tokio::time::sleep(std::time::Duration::from_secs(1u64 << attempt)).await;
                }
            }
        }
    }
    Err(last_err.unwrap_or_else(|| ApiError::Internal("ASMRHoney请求失败".into())))
}

/// 一张作品卡的原始字段（py `_cards` / `_creator_items` 的 dict）。
struct Card {
    id: String,
    title: String,
    cover: String,
    remark: String,
}

impl Card {
    fn to_item(&self) -> Value {
        item_json(&self.id, &self.title, &self.cover, &self.remark)
    }
}

/// py `_cards`：分区页 HTML 抓专辑/单片卡，同 kind+slug 去重保序。
fn parse_cards(html: &str) -> Vec<Card> {
    let mut items = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for cap in CARD_RE.captures_iter(html) {
        let path = &cap[1];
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
        let title = match H3_RE.captures(block) {
            Some(m) => clean(&m[1]),
            None => slug.clone(),
        };
        // 封面：块内首个 img，跳过创作者头像/封面图；缺省按 kind 拼 cdn。
        let mut pic = String::new();
        for img in IMG_RE.captures_iter(block) {
            let src = &img[1];
            if src.contains("creator-avatars") || src.contains("creator-covers") {
                continue;
            }
            pic = src.to_string();
            break;
        }
        if pic.is_empty() {
            pic = if kind == "album" {
                format!("{CDN}/audio-albums/{slug}/cover.jpg")
            } else {
                format!("{CDN}/clips/{slug}/cover.jpg")
            };
        }
        // 备注：creator-name 元素文本，缺省块内首个 <p> 文本（py 备注
        // 只取创作者名，其正则命中的轨数串 dm 在原文里算了但没用）。
        let creator = match CREATOR_NAME_RE.captures(block) {
            Some(m) => clean(&m[1]),
            None => match P_RE.captures(block) {
                Some(m) => clean(&m[1]),
                None => String::new(),
            },
        };
        items.push(Card {
            id: key,
            title,
            cover: pic,
            remark: creator,
        });
    }
    items
}

/// py `_creator_items`：/creators/ 页抓创作者卡，id `creator:<slug>`，
/// 名字取块内 h2/h3、封面取首个 img（不跳过任何图），备注空。
fn parse_creator_cards(html: &str) -> Vec<Card> {
    let mut items = Vec::new();
    let mut seen: HashSet<String> = HashSet::new();
    for cap in CREATOR_CARD_RE.captures_iter(html) {
        let slug = cap[1].to_string();
        if !seen.insert(slug.clone()) {
            continue;
        }
        let block = &cap[2];
        let name = match H23_RE.captures(block) {
            Some(m) => clean(&m[1]),
            None => slug.clone(),
        };
        let pic = IMG_RE
            .captures(block)
            .map(|m| m[1].to_string())
            .unwrap_or_default();
        items.push(Card {
            id: format!("creator:{slug}"),
            title: name,
            cover: pic,
            remark: String::new(),
        });
    }
    items
}

/// py `_ld_json`：抽全部 ld+json script 块并逐块解析，坏块跳过。
fn ld_json(html: &str) -> Vec<Value> {
    let mut out = Vec::new();
    for cap in LDJSON_RE.captures_iter(html) {
        if let Ok(v) = serde_json::from_str::<Value>(&cap[1]) {
            out.push(v);
        }
    }
    out
}

/// 专辑页解析结果（py detailContent 的 album 分支）。
struct AlbumPage {
    title: String,
    cover: String,
    synopsis: String,
    /// (集名, 直链)，集名里的 '#'、'$' 已照 py 换 '_'。
    tracks: Vec<(String, String)>,
}

fn parse_album_page(html: &str, slug: &str) -> AlbumPage {
    let mut title = slug.to_string();
    let mut pic = String::new();
    let mut desc = String::new();
    let mut tracks: Vec<(String, String)> = Vec::new();
    for doc in ld_json(html) {
        if text_of(&doc, &["@type"]) != "CollectionPage" {
            continue;
        }
        let name = text_of(&doc, &["name"]);
        if !name.is_empty() {
            title = name;
        }
        pic = text_of(&doc, &["image"]);
        desc = text_of(&doc, &["description"]);
        let elements = get(&doc, "mainEntity")
            .and_then(|m| get(m, "itemListElement"))
            .and_then(arr_of);
        if let Some(elements) = elements {
            for el in elements {
                let Some(item) = get(el, "item") else {
                    continue;
                };
                let nm = text_of(item, &["name"]).replace('#', "_").replace('$', "_");
                let cu = text_of(item, &["contentUrl"]);
                if !cu.is_empty() {
                    tracks.push((nm, cu));
                }
            }
        }
    }
    if tracks.is_empty() {
        // 兜底：页面里 cdn mp3 直链去重排序，集名取路径倒数第二段。
        let mut urls: Vec<String> = MP3_RE
            .find_iter(html)
            .map(|m| m.as_str().to_string())
            .collect::<HashSet<_>>()
            .into_iter()
            .collect();
        urls.sort();
        for cu in urls {
            let parts: Vec<&str> = cu.split('/').collect();
            let nm = if parts.len() >= 2 {
                parts[parts.len() - 2].to_string()
            } else {
                String::new()
            };
            tracks.push((nm, cu));
        }
    }
    AlbumPage {
        title: clean(&title),
        cover: if pic.is_empty() {
            format!("{CDN}/audio-albums/{slug}/cover.jpg")
        } else {
            pic
        },
        synopsis: clean(&desc),
        tracks,
    }
}

/// 单片页解析结果（py detailContent 的 clip 分支）。
struct ClipPage {
    title: String,
    cover: String,
    /// 播放直链，缺源为空串。
    play: String,
}

fn parse_clip_page(html: &str, slug: &str) -> ClipPage {
    let mut title = slug.to_string();
    let mut pic = String::new();
    let mut play = String::new();
    for doc in ld_json(html) {
        if text_of(&doc, &["@type"]) != "VideoObject" {
            continue;
        }
        let name = text_of(&doc, &["name"]);
        if !name.is_empty() {
            title = name;
        }
        play = text_of(&doc, &["contentUrl"]);
        pic = text_of(&doc, &["thumbnailUrl", "image"]);
    }
    if play.is_empty() {
        // 兜底：cdn mp4 去重排序、排除含 480p 的，取第一个。
        let mut urls: Vec<String> = MP4_RE
            .find_iter(html)
            .map(|m| m.as_str().to_string())
            .filter(|u| !u.contains("480p"))
            .collect::<HashSet<_>>()
            .into_iter()
            .collect();
        urls.sort();
        play = urls.into_iter().next().unwrap_or_default();
    }
    ClipPage {
        title: clean(&title),
        cover: if pic.is_empty() {
            format!("{CDN}/clips/{slug}/cover.jpg")
        } else {
            pic
        },
        play,
    }
}

async fn section_cards(tid: &str) -> ApiResult<Vec<Card>> {
    let html = get_text(&format!("{BASE}/{tid}/")).await?;
    Ok(parse_cards(&html))
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATS.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, _page: i64) -> ApiResult<Value> {
    // py 各分类 pagecount 恒 1：单页，has_more=false，page 不用。
    let tid = if category_id.is_empty() {
        "audio"
    } else {
        category_id
    };
    let cards = if tid == "creators" {
        let html = get_text(&format!("{BASE}/creators/")).await?;
        parse_creator_cards(&html)
    } else if let Some(slug) = tid.strip_prefix("creator:") {
        let html = get_text(&format!("{BASE}/creator/{slug}/")).await?;
        parse_cards(&html)
    } else {
        section_cards(tid).await?
    };
    let items: Vec<Value> = cards.iter().map(|c| c.to_item()).collect();
    Ok(json!({"items": items, "has_more": false}))
}

pub(crate) async fn detail(id: &str) -> ApiResult<Value> {
    let (kind, slug) = match id.split_once(':') {
        Some((k, s)) => (k, s),
        None => ("", id),
    };
    match kind {
        "album" => {
            let html = get_text(&format!("{BASE}/audio/album/{slug}/")).await?;
            let page = parse_album_page(&html, slug);
            let count = page.tracks.len();
            let episodes: Vec<Value> = page
                .tracks
                .iter()
                .map(|(name, url)| episode_json(url, name, id))
                .collect();
            let remarks = if count > 0 {
                format!("{count}轨")
            } else {
                String::new()
            };
            Ok(json!({
                "id": id,
                "title": page.title,
                "cover": page.cover,
                "synopsis": page.synopsis,
                "extra": {"remarks": remarks},
                "episodes": episodes,
            }))
        }
        "creator" => {
            // 契约适配（见文件头偏差登记 2）：聚合该创作者全部作品音轨。
            let html = get_text(&format!("{BASE}/creator/{slug}/")).await?;
            let cards = parse_cards(&html);
            let title = match H1_RE.captures(&html) {
                Some(m) => {
                    let t = clean(&m[1]);
                    if t.is_empty() {
                        slug.to_string()
                    } else {
                        t
                    }
                }
                None => slug.to_string(),
            };
            let mut episodes: Vec<Value> = Vec::new();
            for card in cards.iter().take(12) {
                if episodes.len() >= 200 {
                    break;
                }
                let Some((ckind, cslug)) = card.id.split_once(':') else {
                    continue;
                };
                // 单卡取轨失败跳过不中断。
                let tracks: Vec<(String, String)> = match ckind {
                    "album" => match get_text(&format!("{BASE}/audio/album/{cslug}/")).await {
                        Ok(h) => parse_album_page(&h, cslug).tracks,
                        Err(_) => continue,
                    },
                    "clip" => match get_text(&format!("{BASE}/clip/{cslug}/")).await {
                        Ok(h) => {
                            let cp = parse_clip_page(&h, cslug);
                            if cp.play.is_empty() {
                                Vec::new()
                            } else {
                                vec![("正片".to_string(), cp.play)]
                            }
                        }
                        Err(_) => continue,
                    },
                    _ => continue,
                };
                for (name, url) in tracks {
                    if episodes.len() >= 200 {
                        break;
                    }
                    let ep_title = format!("{} - {}", card.title, name);
                    episodes.push(episode_json(&url, &ep_title, id));
                }
            }
            let count = episodes.len();
            let remarks = if count > 0 {
                format!("{count}轨")
            } else {
                String::new()
            };
            Ok(json!({
                "id": id,
                "title": title,
                "cover": "",
                "synopsis": "",
                "extra": {"remarks": remarks},
                "episodes": episodes,
            }))
        }
        _ => {
            // py detailContent：非 album 一律走 clip 分支（含 clip 与
            // 无前缀 id），照此。
            let html = get_text(&format!("{BASE}/clip/{slug}/")).await?;
            let page = parse_clip_page(&html, slug);
            let episodes = if page.play.is_empty() {
                Vec::new()
            } else {
                vec![episode_json(&page.play, "正片", id)]
            };
            Ok(json!({
                "id": id,
                "title": page.title,
                "cover": page.cover,
                "synopsis": "",
                "extra": {"remarks": ""},
                "episodes": episodes,
            }))
        }
    }
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent：空 key 回空表；否则依次取 audio、asmr 两分区，
    // 标题+备注+id 拼串小写含 key 才收，单分区失败跳过。
    let kw = query.trim().to_lowercase();
    let mut items: Vec<Value> = Vec::new();
    if !kw.is_empty() {
        for tid in ["audio", "asmr"] {
            if let Ok(cards) = section_cards(tid).await {
                for card in cards {
                    let hay = format!("{} {} {}", card.title, card.remark, card.id).to_lowercase();
                    if hay.contains(&kw) {
                        items.push(card.to_item());
                    }
                }
            }
        }
    }
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：id 即直链 URL，原样回，parse=0 带 UA + Referer。
    Ok(json!({
        "url": video_id,
        "header": {"User-Agent": UA, "Referer": format!("{BASE}/")},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn categories_six_pairs() {
        assert_eq!(CATS.len(), 6);
        assert_eq!(CATS[0], ("audio", "音频"));
        assert_eq!(CATS[1], ("asmr", "ASMR视频"));
        assert_eq!(CATS[5], ("creators", "创作者"));
    }

    #[test]
    fn clean_strips_tags_decodes_entities() {
        assert_eq!(clean("<b>樱桃</b> &amp; 蜂蜜"), "樱桃 & 蜂蜜");
        assert_eq!(clean("a&#39;b &quot;c&quot; &lt;d&gt;"), "a'b \"c\" <d>");
        assert_eq!(clean("  多  余\n空白  "), "多 余 空白");
        assert_eq!(clean(""), "");
    }

    #[test]
    fn iso_dur_formats() {
        assert_eq!(iso_dur("PT1H2M3S"), "1:02:03");
        assert_eq!(iso_dur("PT5M30S"), "5:30");
        assert_eq!(iso_dur("PT45S"), "0:45");
        assert_eq!(iso_dur(""), "");
        assert_eq!(iso_dur("abc"), "");
    }

    /// 卡片样本：专辑卡（首图是创作者头像须跳过、备注取 creator-name）
    /// 与单片卡（无 h3 退 slug、无 creator-name 退首个 <p>、封面拼 cdn），
    /// 外加一张与专辑同 slug 的重复卡验去重。
    const CARDS_HTML: &str = r#"<div class="grid">
<a href="/audio/album/sakura-honey/" class="card"><img src="https://cdn.asmrhoney.com/creator-avatars/sakura.jpg"><img src="https://cdn.asmrhoney.com/audio-albums/sakura-honey/thumb.jpg"><h3>樱桃蜂蜜 &amp; 夜话</h3><span class="creator-name">Sakura</span><p>12 tracks</p></a>
<a href="/clip/morning-ear/" class="card"><h3></h3><p>Mio</p></a>
<a href="/audio/album/sakura-honey/" class="card"><h3>重复卡</h3></a>
</div>"#;

    #[test]
    fn parse_cards_fields_and_dedup() {
        let cards = parse_cards(CARDS_HTML);
        assert_eq!(cards.len(), 2);
        let a = &cards[0];
        assert_eq!(a.id, "album:sakura-honey");
        assert_eq!(a.title, "樱桃蜂蜜 & 夜话");
        // 首图是 creator-avatars 须跳过，取第二张。
        assert_eq!(
            a.cover,
            "https://cdn.asmrhoney.com/audio-albums/sakura-honey/thumb.jpg"
        );
        assert_eq!(a.remark, "Sakura");
        let c = &cards[1];
        assert_eq!(c.id, "clip:morning-ear");
        // h3 为空标签时 clean 后为空——py 是 title_m 命中即用其文本，
        // 空 h3 得空标题；此处样本改验无 h3 的情形见下一测试。
        assert_eq!(c.remark, "Mio");
        // 无 img 时按 kind 拼 cdn 封面。
        assert_eq!(
            c.cover,
            "https://cdn.asmrhoney.com/clips/morning-ear/cover.jpg"
        );
    }

    #[test]
    fn parse_cards_title_falls_back_to_slug_without_h3() {
        let html = r#"<a href="/clip/no-title-clip/"><p>Ann</p></a>"#;
        let cards = parse_cards(html);
        assert_eq!(cards.len(), 1);
        assert_eq!(cards[0].title, "no-title-clip");
        assert_eq!(cards[0].remark, "Ann");
    }

    #[test]
    fn parse_creator_cards_fields() {
        let html = r#"<a href="/creator/sakura/" class="c"><img src="https://cdn.asmrhoney.com/creator-avatars/sakura.jpg"><h2>Sakura 老师</h2></a>
<a href="/creator/mio/works"><h3>Mio</h3></a>
<a href="/creator/sakura/"><h2>重复</h2></a>"#;
        let cards = parse_creator_cards(html);
        assert_eq!(cards.len(), 2);
        assert_eq!(cards[0].id, "creator:sakura");
        assert_eq!(cards[0].title, "Sakura 老师");
        assert_eq!(
            cards[0].cover,
            "https://cdn.asmrhoney.com/creator-avatars/sakura.jpg"
        );
        assert_eq!(cards[0].remark, "");
        assert_eq!(cards[1].id, "creator:mio");
        assert_eq!(cards[1].title, "Mio");
        assert_eq!(cards[1].cover, "");
    }

    #[test]
    fn parse_album_page_from_ld_json() {
        let html = r#"<script type="application/ld+json">{"@type":"CollectionPage","name":"夜话专辑","image":"https://cdn.asmrhoney.com/audio-albums/night/cover.jpg","description":"助眠 <b>夜话</b>","mainEntity":{"itemListElement":[{"item":{"name":"第#1$轨","contentUrl":"https://cdn.asmrhoney.com/audio/night/01.mp3"}},{"item":{"name":"第二轨","contentUrl":"https://cdn.asmrhoney.com/audio/night/02.mp3"}},{"item":{"name":"无链轨"}}]}}</script>"#;
        let page = parse_album_page(html, "night");
        assert_eq!(page.title, "夜话专辑");
        assert_eq!(
            page.cover,
            "https://cdn.asmrhoney.com/audio-albums/night/cover.jpg"
        );
        assert_eq!(page.synopsis, "助眠 夜话");
        assert_eq!(page.tracks.len(), 2);
        // 集名 '#'、'$' 照 py 换 '_'。
        assert_eq!(page.tracks[0].0, "第_1_轨");
        assert_eq!(
            page.tracks[0].1,
            "https://cdn.asmrhoney.com/audio/night/01.mp3"
        );
    }

    #[test]
    fn parse_album_page_mp3_fallback_sorted_dedup() {
        let html = r#"<div><a href="https://cdn.asmrhoney.com/audio/rose/part2/02.mp3">2</a><a href="https://cdn.asmrhoney.com/audio/rose/part1/01.mp3">1</a><a href="https://cdn.asmrhoney.com/audio/rose/part1/01.mp3">dup</a></div>"#;
        let page = parse_album_page(html, "rose");
        assert_eq!(page.title, "rose");
        assert_eq!(
            page.cover,
            "https://cdn.asmrhoney.com/audio-albums/rose/cover.jpg"
        );
        assert_eq!(page.tracks.len(), 2);
        // 集名取路径倒数第二段。
        assert_eq!(page.tracks[0].0, "part1");
        assert_eq!(page.tracks[1].0, "part2");
    }

    #[test]
    fn parse_clip_page_ld_and_mp4_fallback() {
        let html = r#"<script type="application/ld+json">{"@type":"VideoObject","name":"晨间耳语","contentUrl":"https://cdn.asmrhoney.com/clips/morning/full.mp4","thumbnailUrl":"https://cdn.asmrhoney.com/clips/morning/t.jpg"}</script>"#;
        let page = parse_clip_page(html, "morning");
        assert_eq!(page.title, "晨间耳语");
        assert_eq!(
            page.play,
            "https://cdn.asmrhoney.com/clips/morning/full.mp4"
        );
        assert_eq!(page.cover, "https://cdn.asmrhoney.com/clips/morning/t.jpg");

        // 无 ld+json：mp4 兜底排除 480p、去重排序取第一个。
        let html2 = r#"<video src="https://cdn.asmrhoney.com/clips/x/720p.mp4"></video><video src="https://cdn.asmrhoney.com/clips/x/480p.mp4"></video><video src="https://cdn.asmrhoney.com/clips/x/720p.mp4"></video>"#;
        let page2 = parse_clip_page(html2, "x");
        assert_eq!(page2.play, "https://cdn.asmrhoney.com/clips/x/720p.mp4");
        assert_eq!(page2.cover, "https://cdn.asmrhoney.com/clips/x/cover.jpg");
    }
}
