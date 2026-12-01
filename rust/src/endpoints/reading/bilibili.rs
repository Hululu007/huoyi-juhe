//! 哔哩哔哩听书（api.bilibili.com，B 站公开 Web 接口）。
//!
//! 照搬 py 原文（火蚁 assets/audio_spiders/bilibili.py）：分类就是
//! 6 个搜索关键词（有声小说/广播剧/评书/相声/英文有声书/同人音声），
//! 分类 id 与名相同；目录与搜索同走 /x/web-interface/search/type
//! （search_type=video + keyword + page），卡片 id 为 bvid；详情走
//! /x/web-interface/view，分集 id 为“bvid|cid”；取流走
//! /x/player/playurl（fnval=16&fourk=0&otype=json），优先 dash.audio
//! 首条 baseUrl/base_url，无则退 durl 首条 url，parse=0 加 UA +
//! Referer 头。请求头带 py 写死的固定 buvid3 Cookie
//! （buvid3=7A75A498-7E2F-45B9-8684-4A8D9CFEE322infoc，py __init__
//! 原文照搬）。
//! 与 py 的差异：①py 的 _get_json 失败重试 3 次，核心只发一次、
//! 失败直接报错（与 tingyou 等核心站一致）；②py 的标题清洗分两步
//! （_clean 去 HTML 标签、_title 再换 #/$），核心同序照搬；③核心
//! search 无页码参数，固定取第 1 页（py searchContent 默认 pg=1）；
//! ④py 取流失败/无地址回空 url 的结果，核心改为报错（无地址回
//! Internal、id 格式不对回 BadRequest）。

use once_cell::sync::Lazy;
use regex::Regex;
use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, text_of, with_query,
};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://api.bilibili.com";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
const REFERER: &str = "https://www.bilibili.com/";
const COOKIE: &str = "buvid3=7A75A498-7E2F-45B9-8684-4A8D9CFEE322infoc";

const CLASSES: [&str; 6] = [
    "有声小说",
    "广播剧",
    "评书",
    "相声",
    "英文有声书",
    "同人音声",
];

static TAG_RE: Lazy<Regex> = Lazy::new(|| Regex::new(r"<[^>]+>").unwrap());

/// py _clean：去 HTML 标签后去空白。
fn clean(text: &str) -> String {
    TAG_RE.replace_all(text, "").trim().to_string()
}

/// py _title：先 _clean，再把 # 与 $ 换成空格。
fn title_clean(text: &str) -> String {
    clean(text)
        .replace('#', " ")
        .replace('$', " ")
        .trim()
        .to_string()
}

/// py _list 里的封面修正：// 开头补 https:。
fn fix_pic(pic: &str) -> String {
    if let Some(rest) = pic.strip_prefix("//") {
        format!("https://{rest}")
    } else {
        pic.to_string()
    }
}

async fn get_json(path: &str, params: &[(&str, &str)]) -> ApiResult<Value> {
    let url = format!("{HOST}{path}");
    let resp = client()?
        .get(&with_query(&url, params))
        .header("User-Agent", UA)
        .header("Referer", REFERER)
        .header("Origin", "https://www.bilibili.com")
        .header("Cookie", COOKIE)
        .header("Accept", "application/json, text/plain, */*")
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!(
            "哔哩哔哩听书请求 HTTP {status}"
        )));
    }
    let text = resp
        .text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let body: Value = serde_json::from_str(&text)?;
    if !body.is_object() {
        return Err(ApiError::Internal("哔哩哔哩听书数据格式无法识别".into()));
    }
    Ok(body)
}

/// py _list：搜索结果行转卡片（备注为时长字符串原文）。
fn list_items(rows: &[Value]) -> Vec<Value> {
    let mut items = Vec::new();
    for r in rows {
        let bvid = text_of(r, &["bvid"]);
        if bvid.is_empty() {
            continue;
        }
        let title = clean(&text_of(r, &["title"]));
        let cover = fix_pic(&text_of(r, &["pic"]));
        let remark = text_of(r, &["duration"]);
        items.push(item_json(&bvid, &title, &cover, &remark));
    }
    items
}

async fn list_by_keyword(keyword: &str, page: i64) -> ApiResult<Vec<Value>> {
    let page_str = page.to_string();
    let resp = get_json(
        "/x/web-interface/search/type",
        &[
            ("search_type", "video"),
            ("keyword", keyword),
            ("page", page_str.as_str()),
        ],
    )
    .await?;
    let rows = get(&resp, "data")
        .and_then(|d| get(d, "result"))
        .and_then(arr_of);
    Ok(match rows {
        Some(rows) => list_items(rows),
        None => Vec::new(),
    })
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(json!({"categories": CLASSES.iter().map(|c| category_json(c, c)).collect::<Vec<_>>()}))
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let keyword = if category_id.is_empty() {
        CLASSES[0]
    } else {
        category_id
    };
    let page = if page < 1 { 1 } else { page };
    let items = list_by_keyword(keyword, page).await?;
    // py pagecount 口径：本页满 20 条认为还有下一页。
    let has_more = items.len() >= 20;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    let resp = get_json("/x/web-interface/view", &[("bvid", series_id)]).await?;
    let d = get(&resp, "data").cloned().unwrap_or(Value::Null);
    let pages = get(&d, "pages").and_then(arr_of);
    let mut episodes = Vec::new();
    if let Some(pages) = pages {
        for p in pages {
            if get(p, "cid").is_none() {
                continue;
            }
            let cid = int_of(p, &["cid"]);
            let raw_title = text_of(p, &["part"]);
            let title = if raw_title.is_empty() {
                title_clean(&format!("第{}集", episodes.len() + 1))
            } else {
                title_clean(&raw_title)
            };
            let video_id = format!("{series_id}|{cid}");
            episodes.push(episode_json(&video_id, &title, series_id));
        }
    }
    let title = clean(&text_of(&d, &["title"]));
    let cover = text_of(&d, &["pic"]);
    let synopsis = clean(&text_of(&d, &["desc"]));
    let owner = get(&d, "owner").cloned().unwrap_or(Value::Null);
    let extra = json!({
        "actor": text_of(&owner, &["name"]),
        "remarks": format!("{}集", episodes.len()),
    });
    Ok(json!({
        "id": series_id,
        "title": title,
        "cover": cover,
        "synopsis": synopsis,
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent 与 _list 同路；核心无页码，固定第 1 页。
    let items = list_by_keyword(query, 1).await?;
    Ok(json!({"items": items}))
}

/// 取流 id 解析：与 py playerContent 一致（bvid|cid 以 | 切一刀）。
fn parse_play_id(raw: &str) -> ApiResult<(String, String)> {
    let raw = raw.trim();
    match raw.split_once('|') {
        Some((bvid, cid)) if !bvid.is_empty() && !cid.is_empty() => {
            Ok((bvid.to_string(), cid.to_string()))
        }
        _ => Err(ApiError::BadRequest("哔哩哔哩听书该集没有播放地址".into())),
    }
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    let (bvid, cid) = parse_play_id(video_id)?;
    let resp = get_json(
        "/x/player/playurl",
        &[
            ("bvid", bvid.as_str()),
            ("cid", cid.as_str()),
            ("fnval", "16"),
            ("fourk", "0"),
            ("otype", "json"),
        ],
    )
    .await?;
    let d = get(&resp, "data").cloned().unwrap_or(Value::Null);
    let mut url = String::new();
    let audios = get(&d, "dash")
        .and_then(|dash| get(dash, "audio"))
        .and_then(arr_of);
    if let Some(first) = audios.and_then(|a| a.first()) {
        url = text_of(first, &["baseUrl", "base_url"]);
    }
    if url.is_empty() {
        let durl = get(&d, "durl").and_then(arr_of);
        if let Some(first) = durl.and_then(|a| a.first()) {
            url = text_of(first, &["url"]);
        }
    }
    if url.is_empty() {
        return Err(ApiError::Internal("哔哩哔哩听书未返回播放地址".into()));
    }
    Ok(json!({
        "url": url,
        "header": {"User-Agent": UA, "Referer": REFERER},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn clean_strips_tags() {
        assert_eq!(clean("<em class=\"keyword\">abc</em> "), "abc");
        assert_eq!(clean(""), "");
        assert_eq!(title_clean("a#b$c"), "a b c");
    }

    #[test]
    fn pic_fix() {
        assert_eq!(
            fix_pic("//i0.hdslb.com/x.jpg"),
            "https://i0.hdslb.com/x.jpg"
        );
        assert_eq!(
            fix_pic("https://i0.hdslb.com/x.jpg"),
            "https://i0.hdslb.com/x.jpg"
        );
    }

    #[test]
    fn play_id_parse() {
        assert_eq!(
            parse_play_id("BV1xx411c7mD|12345").unwrap(),
            ("BV1xx411c7mD".to_string(), "12345".to_string())
        );
        assert!(parse_play_id("BV1xx411c7mD").is_err());
        assert!(parse_play_id("|123").is_err());
        assert!(parse_play_id("BV1|").is_err());
    }

    #[test]
    fn list_items_skip_no_bvid() {
        let rows = vec![
            json!({"bvid": "BV1", "title": "<em>题</em>", "pic": "//a/b.jpg", "duration": "10:00"}),
            json!({"title": "无 id"}),
        ];
        let items = list_items(&rows);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["title"], "题");
        assert_eq!(items[0]["cover"], "https://a/b.jpg");
        assert_eq!(items[0]["remark"], "10:00");
    }
}
