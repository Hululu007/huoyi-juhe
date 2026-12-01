//! 懒人听书（m.lrts.me/ajax/ JSON 接口）。
//!
//! 照搬火蚁 Dart 实现 lib/content_lrts.dart（LrtsSource）：分类表写死
//! 35 个（LrtsCategories）；目录第 1 页走 getResourceList
//! entityType=1&showFilters=1 拿整表 id 清单（albumCount>0 时用
//! albums/albumIds，否则 books/bookIds），后续页凭清单切片走
//! entityType=0&bookIds=[...] 批量取行；详情走 getBookMenu 分页
//! （每页 50、sortType=0）只列 payType=0 的免费章节，再走
//! getBookInfo 取书名/封面/作者/简介；取流是分集自带的 getPlayPath
//! 接口地址，每次现取（地址带时效签名，不缓存），只带 UA 头。
//!
//! 与 Dart 原版的差异：
//! - Dart 的 _categoryBookIds 是 Source 实例字段；核心无实例，改
//!   进程级 Mutex 缓存（分类 id → id 清单），语义一致：没先拉过第
//!   1 页就直接翻后续页时清单为空、回空页，与 Dart 一致。
//! - 搜索照 Dart 原版：真发 ajax/search 接口，仅在结果为空且站方
//!   回登录提示（status 485 或 msg 含「登录」）时才抛错。本站搜索
//!   本质需登录、本源不登录（2026-12-02 本机实测该接口对未登录
//!   请求恒回 status 485），实际效果是回中文错，但口径与原版一
//!   致：站方若开放游客搜索，这里自动有结果。
//! - Dart ContentBook 的 author/intro 卡片字段核心卡片形状没有对
//!   应位，目录卡只保留 remarks 进 remark；详情的 author 进
//!   extra、intro 进 synopsis；详情 note（付费集数说明）进
//!   extra.note。
//! - Dart 请求走 ContentHttp（默认带 contentUserAgent）；核心请求
//!   显式带同一 UA。

use std::collections::HashMap;
use std::sync::Mutex;

use once_cell::sync::Lazy;
use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, str_of, text_of,
    with_query,
};
use crate::error::{ApiError, ApiResult};

const AJAX: &str = "https://m.lrts.me/ajax/";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";
const CATEGORY_PAGE_SIZE: usize = 20;
const EPISODE_PAGE_SIZE: usize = 50;

/// Dart LrtsCategories.values：写死 35 个分类。
const CATEGORIES: [(&str, &str); 35] = [
    ("11", "玄幻奇幻"),
    ("8", "都市传说"),
    ("3109", "穿越架空"),
    ("14", "武侠仙侠"),
    ("3106", "青春校园"),
    ("12", "历史幻想"),
    ("3021", "科幻空间"),
    ("9042", "网游竞技"),
    ("9041", "热血军事"),
    ("44", "官场商战"),
    ("9045", "心理百科"),
    ("9046", "科学科普"),
    ("17", "人物传记"),
    ("3063", "纪实传奇"),
    ("1026", "哲学宗教"),
    ("9044", "文艺文化"),
    ("109", "公开课"),
    ("3059", "投资理财"),
    ("3058", "股市"),
    ("3057", "商业智慧"),
    ("16", "管理营销"),
    ("9048", "创业"),
    ("63", "益智故事"),
    ("3027", "儿童文学"),
    ("9031", "国学启蒙"),
    ("9029", "卡通动画"),
    ("9245", "少儿名著"),
    ("64", "少儿科普"),
    ("68", "少儿英语"),
    ("9060", "戏曲名家"),
    ("95", "豫剧"),
    ("89", "京剧"),
    ("93", "黄梅戏"),
    ("90", "越剧"),
    ("67", "鼓书琴书"),
];

/// Dart _categoryBookIds 的进程级等价：分类 id → 第 1 页拿到的整表
/// id 清单，后续页凭它切片。
static CATEGORY_BOOK_IDS: Lazy<Mutex<HashMap<String, Vec<String>>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

async fn get_json(url: &str) -> ApiResult<Value> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!("懒人听书请求 HTTP {status}")));
    }
    let text = resp
        .text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let body: Value = serde_json::from_str(&text)?;
    if !body.is_object() {
        return Err(ApiError::Internal("懒人听书数据格式无法识别".into()));
    }
    Ok(body)
}

/// Dart _bookFromRow 的封面处理：不含 180 的封面在扩展名前插入
/// _180x254。
fn sized_cover(raw: &str) -> String {
    if raw.is_empty() || raw.contains("180") {
        return raw.to_string();
    }
    match raw.rfind('.') {
        Some(dot) if dot > 0 => format!("{}_180x254{}", &raw[..dot], &raw[dot..]),
        _ => raw.to_string(),
    }
}

/// Dart _bookFromRow 转卡片：id 或标题为空的行丢弃（回 None）。
/// 标题按 tags 带 [VIP]/[精品] 前缀；remark 为“完本/连载 · N 集”。
fn book_item(row: &Value) -> Option<Value> {
    if row.as_object().is_none() {
        return None;
    }
    let id = text_of(row, &["id"]);
    let mut title = text_of(row, &["name"]);
    let tags = text_of(row, &["tags"]);
    if tags.contains("VIP") {
        title = format!("[VIP] {title}");
    } else if tags.contains("精品") {
        title = format!("[精品] {title}");
    }
    if id.is_empty() || title.is_empty() {
        return None;
    }
    let cover = sized_cover(&text_of(row, &["cover"]));
    let finished = int_of(row, &["state"]) == 2;
    let sections = int_of(row, &["sections"]);
    let mut remark = if finished { "完本" } else { "连载" }.to_string();
    if sections > 0 {
        remark.push_str(&format!(" · {sections} 集"));
    }
    Some(item_json(&id, &title, &cover, &remark))
}

fn book_items(root: &Value) -> Vec<Value> {
    let use_albums = int_of(root, &["albumCount"]) > 0;
    let rows = get(root, if use_albums { "albums" } else { "books" }).and_then(arr_of);
    match rows {
        Some(rows) => rows.iter().filter_map(book_item).collect(),
        None => Vec::new(),
    }
}

fn id_list(root: &Value) -> Vec<String> {
    let use_albums = int_of(root, &["albumCount"]) > 0;
    let rows = get(root, if use_albums { "albumIds" } else { "bookIds" }).and_then(arr_of);
    match rows {
        Some(rows) => rows.iter().map(str_of).collect(),
        None => Vec::new(),
    }
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATEGORIES.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    if page <= 1 {
        let root = get_json(&format!(
            "{AJAX}getResourceList?dsize={CATEGORY_PAGE_SIZE}&entityId={category_id}&entityType=1&pageNum=1&showFilters=1"
        ))
        .await?;
        let ids = id_list(&root);
        if let Ok(mut cache) = CATEGORY_BOOK_IDS.lock() {
            cache.insert(category_id.to_string(), ids.clone());
        }
        let items = book_items(&root);
        return Ok(json!({"items": items, "has_more": ids.len() > CATEGORY_PAGE_SIZE}));
    }
    let ids = CATEGORY_BOOK_IDS
        .lock()
        .ok()
        .and_then(|cache| cache.get(category_id).cloned())
        .unwrap_or_default();
    let from = ((page - 1) as usize) * CATEGORY_PAGE_SIZE;
    if from >= ids.len() {
        return Ok(json!({"items": [], "has_more": false}));
    }
    let slice: Vec<String> = ids
        .iter()
        .skip(from)
        .take(CATEGORY_PAGE_SIZE)
        .cloned()
        .collect();
    let root = get_json(&format!(
        "{AJAX}getResourceList?dsize={CATEGORY_PAGE_SIZE}&entityId={category_id}&entityType=0&pageNum=0&showFilters=0&page={page}&bookIds=[{}]",
        slice.join(",")
    ))
    .await?;
    let items = book_items(&root);
    Ok(json!({"items": items, "has_more": from + CATEGORY_PAGE_SIZE < ids.len()}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    // 分集：getBookMenu 分页拉全，只列免费章节（payType=0）。
    let mut episodes: Vec<Value> = Vec::new();
    let mut total_sections: i64 = 0;
    let mut skipped: i64 = 0;
    let mut page: i64 = 1;
    loop {
        let menu = get_json(&format!(
            "{AJAX}getBookMenu?bookId={series_id}&pageNum={page}&pageSize={EPISODE_PAGE_SIZE}&sortType=0"
        ))
        .await?;
        let rows = get(&menu, "list").and_then(arr_of);
        if page == 1 {
            total_sections = int_of(&menu, &["sections"]);
        }
        let row_count = rows.map(|r| r.len()).unwrap_or(0);
        if let Some(rows) = rows {
            for row in rows {
                if row.as_object().is_none() {
                    continue;
                }
                // Dart int.tryParse('${payType}') == 0：缺失/不可解析
                // 得 null ≠ 0，按付费跳过，不能用 int_of 的缺失回 0。
                let free = get(row, "payType")
                    .map(|v| str_of(v).parse::<i64>().ok() == Some(0))
                    .unwrap_or(false);
                if !free {
                    skipped += 1;
                    continue;
                }
                let title = text_of(row, &["name"]);
                if title.is_empty() {
                    continue;
                }
                let section = text_of(row, &["section"]);
                let video_id = format!(
                    "{AJAX}getPlayPath?entityId={series_id}&entityType=3&opType=1&sections=[{section}]&type=0"
                );
                episodes.push(episode_json(&video_id, &title, series_id));
            }
        }
        if row_count < EPISODE_PAGE_SIZE {
            break;
        }
        page += 1;
        if total_sections > 0 && (episodes.len() as i64) + skipped >= total_sections {
            break;
        }
    }
    // 书信息：getBookInfo，简介优先 extraInfos 首条 content。
    let info = get_json(&format!("{AJAX}getBookInfo?id={series_id}")).await?;
    let mut intro = String::new();
    if let Some(extra) = get(&info, "extraInfos").and_then(arr_of) {
        if let Some(first) = extra.first() {
            if first.as_object().is_some() {
                intro = text_of(first, &["content"]);
            }
        }
    }
    if intro.is_empty() {
        intro = text_of(&info, &["desc"]);
    }
    let title = text_of(&info, &["name"]);
    let cover = text_of(&info, &["bestCover"]);
    let author = text_of(&info, &["author"]);
    let remarks = if total_sections > 0 {
        format!("共 {total_sections} 集")
    } else {
        String::new()
    };
    let note = if skipped > 0 && total_sections > 0 {
        format!(
            "全 {total_sections} 集，本源只列免费的 {} 集",
            episodes.len()
        )
    } else {
        String::new()
    };
    Ok(json!({
        "id": series_id,
        "title": title,
        "cover": cover,
        "synopsis": intro,
        "extra": {"author": author, "remarks": remarks, "note": note},
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // 照 Dart 原版：真发 ajax/search（核心 search 无页码参数，固定
    // 第 1 页、pageSize=40、searchOption=1），行走 _bookFromRow 同款
    // 映射；仅在结果为空且站方回登录提示（status 485 或 msg 含
    // 「登录」）时抛错——本站搜索本质需登录、本源不登录，不冒充。
    let url = with_query(
        &format!("{AJAX}search"),
        &[
            ("keyWord", query),
            ("pageSize", "40"),
            ("pageNum", "1"),
            ("searchOption", "1"),
        ],
    );
    let root = get_json(&url).await?;
    let rows = get(&root, "data")
        .and_then(|d| get(d, "bookResult"))
        .and_then(|b| get(b, "list"))
        .and_then(arr_of);
    let items: Vec<Value> = match rows {
        Some(rows) => rows.iter().filter_map(book_item).collect(),
        None => Vec::new(),
    };
    if items.is_empty() {
        let status = int_of(&root, &["status"]);
        let msg = text_of(&root, &["msg"]);
        if status == 485 || msg.contains("登录") {
            return Err(ApiError::Internal(
                "懒人听书搜索需登录，本源不登录，暂不支持搜索".into(),
            ));
        }
    }
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // 分集 id 本身就是 getPlayPath 接口地址（详情时拼好）；播放地址
    // 带时效签名，每次现取不缓存（Dart audioTrack 同口径）。
    if !video_id.starts_with(AJAX) {
        return Err(ApiError::BadRequest(
            "懒人听书免费章节缺少播放接口地址".into(),
        ));
    }
    let root = get_json(video_id).await?;
    let rows = get(&root, "list").and_then(arr_of);
    let first = rows.and_then(|r| r.first());
    let path = match first {
        Some(row) if row.as_object().is_some() => text_of(row, &["path"]),
        _ => String::new(),
    };
    if path.is_empty() {
        let msg = text_of(&root, &["msg"]);
        let msg = if msg.is_empty() {
            "无法获取音频地址".to_string()
        } else {
            msg
        };
        return Err(ApiError::Internal(format!("懒人听书{msg}")));
    }
    Ok(json!({
        "url": path,
        "header": {"User-Agent": UA},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn categories_count_35() {
        assert_eq!(CATEGORIES.len(), 35);
        assert_eq!(CATEGORIES[0], ("11", "玄幻奇幻"));
        assert_eq!(CATEGORIES[34], ("67", "鼓书琴书"));
    }

    #[test]
    fn cover_sizing() {
        assert_eq!(
            sized_cover("https://img.example.com/a/b.jpg"),
            "https://img.example.com/a/b_180x254.jpg"
        );
        assert_eq!(
            sized_cover("https://img.example.com/a/b_180.jpg"),
            "https://img.example.com/a/b_180.jpg"
        );
        assert_eq!(sized_cover(""), "");
        assert_eq!(sized_cover("noext"), "noext");
    }

    #[test]
    fn book_row_mapping() {
        let row = json!({
            "id": 42, "name": " 剑来 ", "cover": "https://i/x.png",
            "tags": "VIP 连载", "state": "2", "sections": 120,
            "author": "烽火", "recReason": "推荐语", "desc": "简介"
        });
        let item = book_item(&row).unwrap();
        assert_eq!(item["id"], "42");
        assert_eq!(item["title"], "[VIP] 剑来");
        assert_eq!(item["cover"], "https://i/x_180x254.png");
        assert_eq!(item["remark"], "完本 · 120 集");
        let plain = json!({"id": "7", "name": "凡人", "state": 1, "sections": 0});
        let item = book_item(&plain).unwrap();
        assert_eq!(item["title"], "凡人");
        assert_eq!(item["remark"], "连载");
        assert!(book_item(&json!({"id": "", "name": "x"})).is_none());
        assert!(book_item(&json!({"id": "1", "name": "  "})).is_none());
    }
}
