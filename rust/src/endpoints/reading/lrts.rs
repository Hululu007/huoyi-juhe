//! 懒人听书（lrts，m.lrts.me/ajax 接口站，听书）。
//!
//! 源文件：火蚁TV Dart 原生源 `lib/content_lrts.dart`（LrtsSource），
//! 本模块逐函数对照移植：categories ↔ LrtsCategories.values、
//! catalog ↔ catalog、detail ↔ detail、search ↔ search、
//! play ↔ audioTrack（核心契约里取流叫 play，入参即 Dart 的
//! chapter.id）。取数口径照 `lib/content_http.dart`：UA 用
//! contentUserAgent、响应按 contentJsonObject 解析（JSON 不是对象
//! 时报数据无法识别）。
//!
//! 源站口径（Dart 的 note 原文，一字不改）：「分类/详情/播放已实拉；
//! 只列免费章节，付费章节需登录不在本源内；播放地址带时效签名，每
//! 次现取不缓存；搜索需登录，本源不登录故搜索不可用」。即 detail
//! 只列 payType==0 的免费章、付费章只计数跳过；search 撞登录墙时
//! 照 Dart 的 AppFailure 原文报错。
//!
//! 适配登记（核心契约与 Dart 形状不同处）：
//! - Dart 的 _categoryBookIds 是 LrtsSource 实例字段，核心无实例，
//!   改用进程级静态缓存（CATEGORY_BOOK_IDS），按分类 id 存第 1 页
//!   拿到的完整 id 列表，供 page>1 切片取书，与 Dart 行为一致
//!   （无缓存时 page>1 回空列表）。
//! - Dart 的 detail note 字段（「全 N 集，本源只列免费的 M 集」）
//!   在核心详情契约里没有 note 键，放进 extra.note，remarks 仍放
//!   extra.remarks（「共 N 集」）。
//! - 核心卡片（item_json）只有 remark 字段，_bookFromRow 算出的
//!   intro 在卡片里不落字段；detail 的简介走 getBookInfo 口径
//!   （extraInfos[0].content，无则 desc），与 Dart 一致。
//! - 核心 search 签名没有页码，固定取第 1 页（Dart 用请求页码）。
//! - catalog page>1 的 bookIds 参数：Dart 是字符串直拼进 URL 的
//!   `bookIds=[id,id,...]`，方括号与逗号未编码；这里同样手动拼
//!   URL 保持原样，不走 with_query（它会把方括号/逗号编码）。

use std::collections::HashMap;
use std::sync::Mutex;

use once_cell::sync::Lazy;
use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, obj_of, text_of,
    with_query,
};
use crate::error::{ApiError, ApiResult};

const AJAX: &str = "https://m.lrts.me/ajax/";
/// content_http.dart 的 contentUserAgent 原文。
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0 Safari/537.36";
const CATEGORY_PAGE_SIZE: i64 = 20;
const EPISODE_PAGE_SIZE: usize = 50;

/// LrtsCategories.values 原样（id, 名），共 35 对。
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

/// Dart LrtsSource._categoryBookIds 的进程级对应（见文件头适配登记）。
static CATEGORY_BOOK_IDS: Lazy<Mutex<HashMap<String, Vec<String>>>> =
    Lazy::new(|| Mutex::new(HashMap::new()));

/// Dart `'${row[key] ?? ''}'`：字符串原样（不去空白），数字/布尔按
/// 字面，null/缺失/复合值为空。
fn raw_of(v: &Value, key: &str) -> String {
    match get(v, key) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        Some(Value::Bool(b)) => b.to_string(),
        _ => String::new(),
    }
}

/// Dart `'$e'`（id 列表元素转字符串）：与 raw_of 同口径，null 为
/// 字面 "null"。
fn dart_str(v: &Value) -> String {
    match v {
        Value::String(s) => s.clone(),
        Value::Number(n) => n.to_string(),
        Value::Bool(b) => b.to_string(),
        Value::Null => "null".to_string(),
        _ => String::new(),
    }
}

/// GET + contentJsonObject 口径：非 200、解析失败、非对象都报错。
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

/// Dart _bookFromRow 的封面改写：非空且不含 "180" 时，在最后一个
/// '.' 前插 "_180x254"（无 '.' 或 '.' 在首位时原样）。
fn cover_180x254(cover: &str) -> String {
    if cover.is_empty() || cover.contains("180") {
        return cover.to_string();
    }
    match cover.rfind('.') {
        Some(dot) if dot > 0 => format!("{}_180x254{}", &cover[..dot], &cover[dot..]),
        _ => cover.to_string(),
    }
}

/// Dart _bookFromRow 的标题前缀：tags 含 VIP 加 "[VIP] "，否则含
/// 精品加 "[精品] "（else-if，VIP 优先）。
fn prefixed_title(name: &str, tags: &str) -> String {
    let title = name.trim();
    if tags.contains("VIP") {
        format!("[VIP] {title}")
    } else if tags.contains("精品") {
        format!("[精品] {title}")
    } else {
        title.to_string()
    }
}

/// Dart _bookFromRow 的备注：state==2 为「完本」否则「连载」，
/// sections>0 追加 " · N 集"。
fn remark_of(state: i64, sections: i64) -> String {
    let mut remark = if state == 2 { "完本" } else { "连载" }.to_string();
    if sections > 0 {
        remark.push_str(&format!(" · {sections} 集"));
    }
    remark
}

/// Dart _bookFromRow 的 intro：recReason 为空或字面 "null" 时取 desc。
fn intro_of(rec_reason: &str, desc: &str) -> String {
    let intro = if rec_reason.is_empty() || rec_reason == "null" {
        desc
    } else {
        rec_reason
    };
    intro.trim().to_string()
}

/// Dart ContentBook 的对应（intro 只在 Dart 模型里存在，核心卡片
/// 不落字段，保留计算口径以便对照）。
struct Book {
    id: String,
    title: String,
    cover: String,
    #[allow(dead_code)]
    author: String,
    #[allow(dead_code)]
    intro: String,
    remark: String,
}

/// Dart _bookFromRow 逐行对照。
fn book_from_row(row: &Value) -> Book {
    let cover = cover_180x254(&raw_of(row, "cover"));
    let title = prefixed_title(&text_of(row, &["name"]), &raw_of(row, "tags"));
    let state = int_of(row, &["state"]);
    let sections = int_of(row, &["sections"]);
    Book {
        id: raw_of(row, "id"),
        title,
        cover,
        author: text_of(row, &["author"]),
        intro: intro_of(&raw_of(row, "recReason"), &raw_of(row, "desc")),
        remark: remark_of(state, sections),
    }
}

/// 行列表转卡片：非对象行跳过，id/title 为空的行跳过（Dart 同）。
fn books_from_rows(rows: &[Value]) -> Vec<Value> {
    let mut items = Vec::new();
    for row in rows {
        if obj_of(row).is_none() {
            continue;
        }
        let book = book_from_row(row);
        if book.id.is_empty() || book.title.is_empty() {
            continue;
        }
        items.push(item_json(&book.id, &book.title, &book.cover, &book.remark));
    }
    items
}

/// getResourceList 的 albums/books 二选一（albumCount>0 用 albums）。
fn resource_rows(root: &Value) -> Vec<Value> {
    let use_albums = int_of(root, &["albumCount"]) > 0;
    let key = if use_albums { "albums" } else { "books" };
    get(root, key).and_then(arr_of).cloned().unwrap_or_default()
}

/// Dart detail 里章节 id 的拼法（getPlayPath 接口地址原样字符串）。
fn play_path_url(book_id: &str, section: &str) -> String {
    format!(
        "{AJAX}getPlayPath?entityId={book_id}&entityType=3&opType=1&sections=[{section}]&type=0"
    )
}

/// play 的入参校验：必须以 ajax 基址开头（Dart audioTrack 同）。
fn is_play_path(id: &str) -> bool {
    id.starts_with(AJAX)
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATEGORIES.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    if page <= 1 {
        let url = format!(
            "{AJAX}getResourceList?dsize={CATEGORY_PAGE_SIZE}&entityId={category_id}&entityType=1&pageNum=1&showFilters=1"
        );
        let root = get_json(&url).await?;
        let use_albums = int_of(&root, &["albumCount"]) > 0;
        let ids_key = if use_albums { "albumIds" } else { "bookIds" };
        let ids: Vec<String> = get(&root, ids_key)
            .and_then(arr_of)
            .map(|list| list.iter().map(dart_str).collect())
            .unwrap_or_default();
        if let Ok(mut cache) = CATEGORY_BOOK_IDS.lock() {
            cache.insert(category_id.to_string(), ids.clone());
        }
        let rows = resource_rows(&root);
        let items = books_from_rows(&rows);
        let has_more = ids.len() as i64 > CATEGORY_PAGE_SIZE;
        return Ok(json!({"items": items, "has_more": has_more}));
    }
    let ids: Vec<String> = CATEGORY_BOOK_IDS
        .lock()
        .ok()
        .and_then(|cache| cache.get(category_id).cloned())
        .unwrap_or_default();
    let from = (page - 1) * CATEGORY_PAGE_SIZE;
    if from >= ids.len() as i64 {
        return Ok(json!({"items": [], "has_more": false}));
    }
    let from_usize = from as usize;
    let slice: Vec<String> = ids
        .iter()
        .skip(from_usize)
        .take(CATEGORY_PAGE_SIZE as usize)
        .cloned()
        .collect();
    // bookIds 的方括号与逗号按 Dart 原样直拼进 URL，不编码（见文件头）。
    let url = format!(
        "{AJAX}getResourceList?dsize={CATEGORY_PAGE_SIZE}&entityId={category_id}&entityType=0&pageNum=0&showFilters=0&page={page}&bookIds=[{}]",
        slice.join(",")
    );
    let root = get_json(&url).await?;
    let rows = resource_rows(&root);
    let items = books_from_rows(&rows);
    let has_more = from + CATEGORY_PAGE_SIZE < ids.len() as i64;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(book_id: &str) -> ApiResult<Value> {
    let mut episodes: Vec<Value> = Vec::new();
    let mut total_sections: i64 = 0;
    let mut skipped: i64 = 0;
    let mut page: i64 = 1;
    loop {
        let url = format!(
            "{AJAX}getBookMenu?bookId={book_id}&pageNum={page}&pageSize={EPISODE_PAGE_SIZE}&sortType=0"
        );
        let menu = get_json(&url).await?;
        let rows = get(&menu, "list")
            .and_then(arr_of)
            .cloned()
            .unwrap_or_default();
        if page == 1 {
            total_sections = int_of(&menu, &["sections"]);
        }
        for row in &rows {
            if obj_of(row).is_none() {
                continue;
            }
            // 只收 payType==0 的免费章；付费章只计数跳过（Dart 同序：
            // 先判付费再判标题，付费空名章也计 skipped）。
            let free = int_of(row, &["payType"]) == 0;
            if !free {
                skipped += 1;
                continue;
            }
            let title = text_of(row, &["name"]);
            if title.is_empty() {
                continue;
            }
            let section = raw_of(row, "section");
            episodes.push(episode_json(
                &play_path_url(book_id, &section),
                &title,
                book_id,
            ));
        }
        if rows.len() < EPISODE_PAGE_SIZE {
            break;
        }
        page += 1;
        if total_sections > 0 && episodes.len() as i64 + skipped >= total_sections {
            break;
        }
    }
    let info = get_json(&format!("{AJAX}getBookInfo?id={book_id}")).await?;
    let extra_infos = get(&info, "extraInfos").and_then(arr_of);
    let mut synopsis = String::new();
    if let Some(first) = extra_infos.and_then(|list| list.first()) {
        if obj_of(first).is_some() {
            synopsis = text_of(first, &["content"]);
        }
    }
    if synopsis.is_empty() {
        synopsis = text_of(&info, &["desc"]);
    }
    let remarks = if total_sections > 0 {
        format!("共 {total_sections} 集")
    } else {
        String::new()
    };
    let mut extra = json!({
        "author": text_of(&info, &["author"]),
        "remarks": remarks,
    });
    if skipped > 0 && total_sections > 0 {
        extra["note"] = json!(format!(
            "全 {total_sections} 集，本源只列免费的 {} 集",
            episodes.len()
        ));
    }
    Ok(json!({
        "id": book_id,
        "title": text_of(&info, &["name"]),
        "cover": raw_of(&info, "bestCover"),
        "synopsis": synopsis,
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // 核心 search 无页码，固定第 1 页（Dart 用请求页码，见文件头）。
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
    let status = int_of(&root, &["status"]);
    let data = get(&root, "data").cloned().unwrap_or(Value::Null);
    let book_result = get(&data, "bookResult").cloned().unwrap_or(Value::Null);
    let rows = get(&book_result, "list")
        .and_then(arr_of)
        .cloned()
        .unwrap_or_default();
    if rows.is_empty() && (status == 485 || text_of(&root, &["msg"]).contains("登录")) {
        return Err(ApiError::Internal(
            "懒人听书搜索需登录，本源不登录，暂不支持搜索".into(),
        ));
    }
    let items = books_from_rows(&rows);
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    if !is_play_path(video_id) {
        return Err(ApiError::BadRequest(
            "懒人听书免费章节缺少播放接口地址".into(),
        ));
    }
    let root = get_json(video_id).await?;
    let msg = {
        let m = text_of(&root, &["msg"]);
        if m.is_empty() {
            "无法获取音频地址".to_string()
        } else {
            m
        }
    };
    let rows = get(&root, "list")
        .and_then(arr_of)
        .cloned()
        .unwrap_or_default();
    let first = rows.first().filter(|r| obj_of(r).is_some());
    let Some(first) = first else {
        return Err(ApiError::Internal(msg));
    };
    let path = text_of(first, &["path"]);
    if path.is_empty() {
        return Err(ApiError::Internal(msg));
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
    fn categories_table_shape() {
        assert_eq!(CATEGORIES.len(), 35);
        assert_eq!(CATEGORIES[0], ("11", "玄幻奇幻"));
        assert_eq!(CATEGORIES[34], ("67", "鼓书琴书"));
    }

    #[test]
    fn cover_rewrite_rules() {
        assert_eq!(
            cover_180x254("https://x.com/a/b.jpg"),
            "https://x.com/a/b_180x254.jpg"
        );
        // 已含 180 的原样。
        assert_eq!(
            cover_180x254("https://x.com/a_180x254.jpg"),
            "https://x.com/a_180x254.jpg"
        );
        assert_eq!(cover_180x254(""), "");
        // '.' 在首位时原样。
        assert_eq!(cover_180x254(".jpg"), ".jpg");
        // 无扩展名的地址：Dart 原版同样按最后一个 '.' 插（命中的
        // 是域名里的点），移植逐字对译、不自加扩展名判据
        // （2026-12-02 测试实证后按原版口径修正本断言）。
        assert_eq!(
            cover_180x254("https://x.com/cover"),
            "https://x_180x254.com/cover"
        );
    }

    #[test]
    fn title_prefix_rules() {
        assert_eq!(prefixed_title(" 书名 ", "VIP专区"), "[VIP] 书名");
        assert_eq!(prefixed_title("书名", "精品"), "[精品] 书名");
        // else-if：同时含 VIP 与精品时 VIP 优先。
        assert_eq!(prefixed_title("书名", "VIP精品"), "[VIP] 书名");
        assert_eq!(prefixed_title("书名", ""), "书名");
    }

    #[test]
    fn remark_rules() {
        assert_eq!(remark_of(2, 10), "完本 · 10 集");
        assert_eq!(remark_of(2, 0), "完本");
        assert_eq!(remark_of(1, 3), "连载 · 3 集");
        assert_eq!(remark_of(0, 0), "连载");
    }

    #[test]
    fn intro_fallback_rules() {
        assert_eq!(intro_of("推荐语", "简介"), "推荐语");
        assert_eq!(intro_of("", "简介"), "简介");
        assert_eq!(intro_of("null", "简介"), "简介");
        assert_eq!(intro_of(" 推荐语 ", ""), "推荐语");
    }

    #[test]
    fn book_from_row_full() {
        let row = json!({
            "id": 123,
            "name": " 盗墓笔记 ",
            "cover": "https://x.com/c.jpg",
            "author": " 南派三叔 ",
            "tags": "精品",
            "state": "2",
            "sections": 88,
            "recReason": "null",
            "desc": "简介文案"
        });
        let book = book_from_row(&row);
        assert_eq!(book.id, "123");
        assert_eq!(book.title, "[精品] 盗墓笔记");
        assert_eq!(book.cover, "https://x.com/c_180x254.jpg");
        assert_eq!(book.author, "南派三叔");
        assert_eq!(book.intro, "简介文案");
        assert_eq!(book.remark, "完本 · 88 集");
    }

    #[test]
    fn books_from_rows_skips_bad_rows() {
        let rows = vec![
            json!({"id": "1", "name": "甲"}),
            json!({"id": "", "name": "乙"}),
            json!({"id": "3", "name": "  "}),
            json!("not-a-map"),
        ];
        let items = books_from_rows(&rows);
        assert_eq!(items.len(), 1);
        assert_eq!(items[0]["id"], "1");
        assert_eq!(items[0]["remark"], "连载");
    }

    #[test]
    fn play_path_rules() {
        assert_eq!(
            play_path_url("42", "7"),
            "https://m.lrts.me/ajax/getPlayPath?entityId=42&entityType=3&opType=1&sections=[7]&type=0"
        );
        assert!(is_play_path("https://m.lrts.me/ajax/getPlayPath?x=1"));
        assert!(!is_play_path("https://example.com/play"));
        assert!(!is_play_path(""));
    }
}
