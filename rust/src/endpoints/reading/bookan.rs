//! 博看听书（bookan，听书站）。
//!
//! 源文件：火蚁TV `assets/audio_spiders/bookan.py` 的 `Spider`
//! （站点名「博看听书」），本模块逐字对照其逻辑移植，不改写口径。
//!
//! 接口 host：
//! - 业务接口 `https://api.bookan.com.cn`（分类目录、专辑分集）；
//! - 搜索接口 `https://es.bookan.com.cn`（`/api/v3/voice/book`）；
//! - 页面 Referer/Origin 在 `https://voicewk.bookan.com.cn`，实例
//!   id 固定 `25304`（py 的 `instance_id` / `instanceId`）。
//!
//! 对应关系（py 方法 → 本模块）：
//! - `homeContent` 的 `classes`（17 对分类，原样照搬）→ `categories`
//! - `categoryContent(tid, pg)` + `_rows` → `catalog`
//! - `detailContent(ids)` → `detail`（循环拉分集页拼 episodes）
//! - `searchContent(key, pg)` + `_rows` → `search`
//! - `playerContent(flag, id)` → `play`（分集 id 本身就是文件直链）
//! - `_title` → `clean_title`（`#`、`$` 换空格再 trim）
//! - `_get_json` → `get_json`（见下方偏差登记）
//!
//! 适配点与偏差登记：
//! - py `_get_json` 超时 75 秒、失败重试共 2 次尝试。核心
//!   `drama::client()` 的全局超时是 20 秒且不可改，本模块的
//!   `get_json` 只保留「最多 2 次尝试」的重试口径，单次超时随
//!   核心全局（20 秒）——这是已登记的偏差，不是个别站私改超时。
//! - py `detailContent` 在专辑名为空时连 `vod_id` 也给空串；核心
//!   契约要求 detail 必有 id，本模块 id 用请求传入的 albumId
//!   兜底（title 仍按 py 给空串），这是已登记的契约适配。
//! - py `searchContent` 有页码参数，核心 `search` 无页码，固定
//!   `pageNum=1`（与 tingyou 等同契约站一致）。
//! - py `_rows` 还产出 `vod_actor`（extra.author）与 `vod_content`
//!   （intro），核心卡片 `item_json` 只有 id/title/cover/remark
//!   四字段，这两项按核心契约不进卡片（detail 的简介 py 本就
//!   为空，不受影响）。
//! - py `homeVideoContent`（首页推荐＝第一分类第 1 页）在核心
//!   契约里没有对应入口，不移植；`catalog` 分类为空时按它取
//!   第一分类 `1314` 兜底。
//! - py 各 Content 方法吞异常回空列表；核心契约是如实报错，
//!   本模块请求/解析失败一律回带「博看听书」前缀的中文错误。

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, str_of, text_of,
    with_query,
};
use crate::error::{ApiError, ApiResult};

const API: &str = "https://api.bookan.com.cn";
const SEARCH_API: &str = "https://es.bookan.com.cn";
const UA: &str = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
/// py `self.headers` 的 Referer；`playerContent` 回的 header 里
/// Referer 也是同一个地址（结尾无斜杠，照 py 原文）。
const REFERER: &str = "https://voicewk.bookan.com.cn/25303/index";
const ORIGIN: &str = "https://voicewk.bookan.com.cn";
const INSTANCE_ID: &str = "25304";

/// 分类表（py `self.classes` 17 对原样，顺序不变）。
const CLASSES: [(&str, &str); 17] = [
    ("1314", "经典必读"),
    ("1320", "国学经典"),
    ("1306", "文学文艺"),
    ("1305", "少年读物"),
    ("1304", "儿童文学"),
    ("1310", "心理哲学"),
    ("1309", "育儿心经"),
    ("1311", "家庭健康"),
    ("1307", "青春励志"),
    ("1312", "历史小说"),
    ("1315", "商业财经"),
    ("1313", "科技科普"),
    ("1303", "故事会"),
    ("1316", "红色岁月"),
    ("1318", "社会观察"),
    ("1317", "音乐戏曲"),
    ("1319", "相声评书"),
];

/// py `_get_json` 的单次尝试：请求头照 py `self.headers` 全套
/// （UA、Referer、Origin、Accept）。
async fn get_json_once(url: &str) -> ApiResult<Value> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Referer", REFERER)
        .header("Origin", ORIGIN)
        .header("Accept", "application/json, text/plain, */*")
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!("博看听书请求 HTTP {status}")));
    }
    let text = resp
        .text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let body: Value = serde_json::from_str(&text)
        .map_err(|e| ApiError::Internal(format!("博看听书数据解析失败：{e}")))?;
    if !body.is_object() {
        return Err(ApiError::Internal("博看听书数据格式无法识别".into()));
    }
    Ok(body)
}

/// py `_get_json`：失败重试，共最多 2 次尝试，最后一次的错误
/// 如实抛出（超时口径随核心全局，见模块头偏差登记）。
async fn get_json(url: &str) -> ApiResult<Value> {
    let mut last_err: Option<ApiError> = None;
    for _ in 0..2 {
        match get_json_once(url).await {
            Ok(body) => return Ok(body),
            Err(e) => last_err = Some(e),
        }
    }
    Err(last_err.unwrap_or_else(|| ApiError::Internal("博看听书请求失败".into())))
}

/// py `_title`：`#`、`$` 换空格后 trim。
fn clean_title(text: &str) -> String {
    text.replace('#', " ").replace('$', " ").trim().to_string()
}

/// py 的真值判定（`if total:`）：数字非 0、字符串非空、布尔原样，
/// null 与复合空值视为假。只用于 `_rows` 里 total 的分支选择。
fn py_truthy(v: &Value) -> bool {
    match v {
        Value::Null => false,
        Value::Bool(b) => *b,
        Value::Number(n) => n.as_f64().is_some_and(|f| f != 0.0),
        Value::String(s) => !s.is_empty(),
        Value::Array(a) => !a.is_empty(),
        Value::Object(m) => !m.is_empty(),
    }
}

/// py `_rows`：取 `data.list` 逐行转卡片。id 缺失（None）的行
/// 跳过；备注＝total 为真时「N集」，否则退 extra.narrator。
fn rows_to_items(data: &Value) -> Vec<Value> {
    let rows = get(data, "data")
        .and_then(|d| get(d, "list"))
        .and_then(arr_of);
    let Some(rows) = rows else {
        return Vec::new();
    };
    let mut items = Vec::new();
    for b in rows {
        if !b.is_object() {
            continue;
        }
        // py `bid = b.get("id"); if bid is None: continue`。
        let Some(id_value) = get(b, "id") else {
            continue;
        };
        if id_value.is_null() {
            continue;
        }
        let id = str_of(id_value);
        let title = text_of(b, &["name"]);
        let cover = text_of(b, &["cover"]);
        let remark = match get(b, "total") {
            Some(total) if py_truthy(total) => format!("{}集", str_of(total)),
            _ => get(b, "extra")
                .map(|ex| text_of(ex, &["narrator"]))
                .unwrap_or_default(),
        };
        items.push(item_json(&id, &title, &cover, &remark));
    }
    items
}

/// 分集文件地址归一（py detailContent 内联逻辑）：`http://`
/// 升 `https://`；升完仍不是 `https://` 开头的返回 None 跳过。
fn normalize_episode_file(raw: &str) -> Option<String> {
    let f = if let Some(rest) = raw.strip_prefix("http://") {
        format!("https://{rest}")
    } else {
        raw.to_string()
    };
    if f.starts_with("https://") {
        Some(f)
    } else {
        None
    }
}

/// py `last_page = int(d.get("last_page") or 1)`：缺失或 0 都回 1。
fn last_page_of(d: &Value) -> i64 {
    let n = int_of(d, &["last_page"]);
    if n == 0 {
        1
    } else {
        n
    }
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CLASSES.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    // 分类为空时取第一分类（py homeVideoContent 的口径）。
    let tid = if category_id.is_empty() {
        CLASSES[0].0
    } else {
        category_id
    };
    let page = if page < 1 { 1 } else { page };
    let page_str = page.to_string();
    let url = with_query(
        &format!("{API}/voice/book/list"),
        &[
            ("instance_id", INSTANCE_ID),
            ("page", page_str.as_str()),
            ("category_id", tid),
            ("num", "24"),
        ],
    );
    let resp = get_json(&url).await?;
    let items = rows_to_items(&resp);
    // py pagecount 按 len(videos) >= 24 判还有下一页。
    let has_more = items.len() >= 24;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(album_id: &str) -> ApiResult<Value> {
    if album_id.is_empty() {
        return Err(ApiError::BadRequest("博看听书专辑 id 为空".into()));
    }
    let mut album_name = String::new();
    let mut episodes: Vec<Value> = Vec::new();
    let mut page: i64 = 1;
    let mut last_page: i64 = 1;
    // py：while page <= last_page and page <= 60。
    while page <= last_page && page <= 60 {
        let page_str = page.to_string();
        let url = with_query(
            &format!("{API}/voice/album/units"),
            &[
                ("album_id", album_id),
                ("page", page_str.as_str()),
                ("num", "200"),
                ("order", "1"),
            ],
        );
        let resp = get_json(&url).await?;
        let d = get(&resp, "data").cloned().unwrap_or(Value::Null);
        if album_name.is_empty() {
            // py：album_name = d.album_name or d.name or ""（首个非空）。
            album_name = text_of(&d, &["album_name", "name"]);
        }
        last_page = last_page_of(&d);
        if let Some(rows) = get(&d, "list").and_then(arr_of) {
            for c in rows {
                if !c.is_object() {
                    continue;
                }
                let raw_file = get(c, "file").map(str_of).unwrap_or_default();
                let Some(file) = normalize_episode_file(&raw_file) else {
                    continue;
                };
                // py：c.title or "第{已收数+1}集"，再过 _title 清洗。
                let raw_title = text_of(c, &["title"]);
                let raw_title = if raw_title.is_empty() {
                    format!("第{}集", episodes.len() + 1)
                } else {
                    raw_title
                };
                let title = clean_title(&raw_title);
                episodes.push(episode_json(&file, &title, album_id));
            }
        }
        page += 1;
    }
    let count = episodes.len();
    let extra = json!({
        "remarks": format!("{count}集"),
    });
    Ok(json!({
        // py 口径 album_name 为空时 vod_id 也为空；核心契约里 id
        // 用请求传入的 albumId 兜底，title 仍给空串（见模块头）。
        "id": album_id,
        "title": album_name,
        "cover": "",
        "synopsis": "",
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // 核心 search 无页码参数，固定 pageNum=1（py 默认页）。
    let url = with_query(
        &format!("{SEARCH_API}/api/v3/voice/book"),
        &[
            ("instanceId", INSTANCE_ID),
            ("keyword", query),
            ("pageNum", "1"),
            ("limitNum", "20"),
        ],
    );
    let resp = get_json(&url).await?;
    let items = rows_to_items(&resp);
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：id 本身就是文件直链，http 开头直回，
    // header 只带 UA 与 Referer（parse=0）。
    let url = video_id.trim();
    if !url.starts_with("http") {
        return Err(ApiError::BadRequest("博看听书该集没有播放地址".into()));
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
    fn classes_count_and_ends() {
        assert_eq!(CLASSES.len(), 17);
        assert_eq!(CLASSES[0], ("1314", "经典必读"));
        assert_eq!(CLASSES[16], ("1319", "相声评书"));
    }

    #[test]
    fn clean_title_replaces_separators() {
        assert_eq!(clean_title("第1集#上"), "第1集 上");
        assert_eq!(clean_title("a$b"), "a b");
        assert_eq!(clean_title("  标题  "), "标题");
        assert_eq!(clean_title(""), "");
    }

    #[test]
    fn rows_total_and_narrator_remarks() {
        let data = json!({"data": {"list": [
            {"id": 101, "name": "甲书", "cover": "https://x/1.jpg", "total": 42,
             "extra": {"narrator": "张三", "author": "李四"}, "intro": "简介"},
            {"id": "102", "name": "乙书", "cover": "", "total": 0,
             "extra": {"narrator": "王五"}},
            {"id": "103", "name": "丙书", "total": "",
             "extra": {"narrator": ""}},
            {"name": "无 id 跳过", "total": 3},
            {"id": null, "name": "null id 跳过"},
        ]}});
        let items = rows_to_items(&data);
        assert_eq!(items.len(), 3);
        assert_eq!(items[0]["id"], "101");
        assert_eq!(items[0]["title"], "甲书");
        assert_eq!(items[0]["cover"], "https://x/1.jpg");
        assert_eq!(items[0]["remark"], "42集");
        // total 为 0（py 假值）退 narrator。
        assert_eq!(items[1]["remark"], "王五");
        // total 空串同样退 narrator，narrator 空则备注空。
        assert_eq!(items[2]["remark"], "");
    }

    #[test]
    fn rows_missing_list_is_empty() {
        assert!(rows_to_items(&json!({})).is_empty());
        assert!(rows_to_items(&json!({"data": {}})).is_empty());
        assert!(rows_to_items(&json!({"data": {"list": []}})).is_empty());
    }

    #[test]
    fn normalize_episode_file_cases() {
        assert_eq!(
            normalize_episode_file("http://cdn.x/a.mp3"),
            Some("https://cdn.x/a.mp3".to_string())
        );
        assert_eq!(
            normalize_episode_file("https://cdn.x/a.mp3"),
            Some("https://cdn.x/a.mp3".to_string())
        );
        assert_eq!(normalize_episode_file("ftp://cdn.x/a.mp3"), None);
        assert_eq!(normalize_episode_file(""), None);
        assert_eq!(normalize_episode_file("/relative/a.mp3"), None);
    }

    #[test]
    fn last_page_defaults_to_one() {
        assert_eq!(last_page_of(&json!({})), 1);
        assert_eq!(last_page_of(&json!({"last_page": 0})), 1);
        assert_eq!(last_page_of(&json!({"last_page": 7})), 7);
        assert_eq!(last_page_of(&json!({"last_page": "3"})), 3);
    }

    #[test]
    fn py_truthy_matches_python() {
        assert!(!py_truthy(&json!(0)));
        assert!(!py_truthy(&json!("")));
        assert!(!py_truthy(&json!(null)));
        assert!(!py_truthy(&json!(false)));
        assert!(py_truthy(&json!(12)));
        // py 里字符串 "0" 非空为真，与数字 0 不同。
        assert!(py_truthy(&json!("0")));
        assert!(py_truthy(&json!(true)));
    }
}
