//! 云图听书（yuntu，听书站，接口 host open-service.yuntuys.com）。
//!
//! 源文件：`assets/audio_spiders/yuntu.py`（火蚁TV tree_104），逐字
//! 对照移植。接口基址 `https://open-service.yuntuys.com/api/w_ys/book`，
//! 路径段 seg `wechat:07955551-706c-4259-9aa0-db4627dfca57` 原样拼入
//! 路径（冒号不编码，与 py 的 `%s` 直拼一致）。请求头与 py
//! `self.headers` 逐项一致（UA / Referer / Origin / Accept）。
//!
//! 函数对应关系（py → 本模块）：
//! - `homeContent` 的 class（13 对固定分类）→ `categories`
//! - `categoryContent` + `_rows` → `catalog`（pageSize=20，
//!   has_more 照 py pagecount 口径：本页满 20 条即还有下一页）
//! - `detailContent` → `detail`（章节分页拉满，pageSize=200，
//!   pageQuery.totalPage 为总页数、上限 60 页）
//! - `searchContent` → `search`（核心 search 无页码参数，固定第 1 页）
//! - `playerContent` → `play`
//!
//! 适配点：
//! - py 的 detail 不回书名/封面（vod_name/vod_pic 恒为空，靠列表卡
//!   回退显示），照此 title/cover/synopsis 给空串，extra 只带
//!   remarks="N章"，id=bookId。
//! - 集的 video_id 就是音频 URL 本身（py 把直链拼进 vod_play_url），
//!   play 收到以 http 开头的 id 直接回该地址加 UA + Referer 头。
//! - 章节音频地址：audioUrl 优先，无则用 audio 字段拼
//!   `https://qiniustorage.yuntuys.com/` + audio（去前导 `/`），
//!   两者皆无跳过该章。
//! - py `_get_json` 失败重试 3 次：本地 get_json 同样最多 3 次尝试，
//!   无长睡眠。
//! - 集标题照 py `_title`：`#`、`$` 换空格并 trim；章名缺失时用
//!   「第N章」（N 为已收章节数 + 1）。

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, str_of, text_of,
};
use crate::error::{ApiError, ApiResult};

const BASE: &str = "https://open-service.yuntuys.com/api/w_ys/book";
const SEG: &str = "wechat:07955551-706c-4259-9aa0-db4627dfca57";
const STORAGE: &str = "https://qiniustorage.yuntuys.com/";
const UA: &str = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
const REFERER: &str = "https://yuntuwechat.yuntuys.com/";
const ORIGIN: &str = "https://yuntuwechat.yuntuys.com";

/// 分类表（py classes 13 对原样）。
const CLASSES: [(&str, &str); 13] = [
    ("124", "听见真知"),
    ("125", "豆瓣高分"),
    ("126", "广播剧"),
    ("127", "影视同期"),
    ("131", "世界名著"),
    ("132", "中国文学"),
    ("142", "悬疑推理"),
    ("152", "儿童文学"),
    ("165", "古代历史"),
    ("148", "创业学院"),
    ("181", "养生保健"),
    ("585", "四史专栏"),
    ("571", "远读重洋"),
];

/// py `_get_json`：带 py `self.headers` 请求并解析 JSON，失败最多
/// 尝试 3 次（无长睡眠），最后一次的错误如实上报。
async fn get_json(url: &str) -> ApiResult<Value> {
    let mut last_err: Option<ApiError> = None;
    for _ in 0..3 {
        let tried = async {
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
                return Err(ApiError::Internal(format!("云图听书请求 HTTP {status}")));
            }
            let text = resp
                .text()
                .await
                .map_err(|e| ApiError::Internal(e.to_string()))?;
            let body: Value = serde_json::from_str(&text)?;
            if !body.is_object() {
                return Err(ApiError::Internal("云图听书数据格式无法识别".into()));
            }
            Ok(body)
        }
        .await;
        match tried {
            Ok(data) => return Ok(data),
            Err(e) => last_err = Some(e),
        }
    }
    Err(last_err.unwrap_or_else(|| ApiError::Internal("云图听书请求失败".into())))
}

/// py `_title`：`#`、`$` 换空格并 trim。
fn clean_title(text: &str) -> String {
    text.replace('#', " ").replace('$', " ").trim().to_string()
}

/// py `urllib.parse.quote(key)`：默认 safe='/'，即 `/` 不编码，
/// 其余非保留字符按 UTF-8 字节百分号编码（空格成 %20，不是 +）。
fn urlencode_key(s: &str) -> String {
    let mut out = String::new();
    for b in s.as_bytes() {
        match b {
            b'A'..=b'Z' | b'a'..=b'z' | b'0'..=b'9' | b'-' | b'_' | b'.' | b'~' | b'/' => {
                out.push(*b as char)
            }
            _ => out.push_str(&format!("%{b:02X}")),
        }
    }
    out
}

/// py 里值的真值判断（章节数备注用）：数字非 0、字符串非空为真。
fn chapters_remark(book: &Value) -> String {
    if let Some(chapters) = get(book, "chapters") {
        let truthy = match chapters {
            Value::Number(n) => {
                n.as_i64().is_some_and(|i| i != 0) || n.as_f64().is_some_and(|f| f != 0.0)
            }
            Value::String(s) => !s.is_empty(),
            Value::Bool(b) => *b,
            _ => false,
        };
        if truthy {
            return format!("{}章", str_of(chapters));
        }
    }
    text_of(book, &["anchorName"])
}

/// py `_rows`：列表行转卡片。bookId 缺失（None）跳过；备注有
/// chapters 时「N章」，否则主播名 anchorName。
fn row_items(rows: &[Value]) -> Vec<Value> {
    let mut items = Vec::new();
    for b in rows {
        if !b.is_object() {
            continue;
        }
        let Some(bid) = get(b, "bookId") else {
            continue;
        };
        if bid.is_null() {
            continue;
        }
        let id = str_of(bid);
        let title = text_of(b, &["bookName"]);
        let cover = text_of(b, &["cover"]);
        let remark = chapters_remark(b);
        items.push(item_json(&id, &title, &cover, &remark));
    }
    items
}

/// 从接口响应里取 `data.list` 行并转卡片（catalog / search 共用）。
fn rows_of(data: &Value) -> Vec<Value> {
    let rows = get(data, "data")
        .and_then(|d| get(d, "list"))
        .and_then(arr_of);
    match rows {
        Some(rows) => row_items(rows),
        None => Vec::new(),
    }
}

/// 章节音频地址拼装：audioUrl 优先；无则 audio 字段拼七牛基址
/// （去前导 `/`）；两者皆无回空串（该章跳过）。
fn chapter_url(chapter: &Value) -> String {
    let direct = text_of(chapter, &["audioUrl"]);
    if !direct.is_empty() {
        return direct;
    }
    let audio = text_of(chapter, &["audio"]);
    if audio.is_empty() {
        return String::new();
    }
    format!("{STORAGE}{}", audio.trim_start_matches('/'))
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CLASSES.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let page = if page < 1 { 1 } else { page };
    let url = format!("{BASE}/getBookListByType/{SEG}/{category_id}?pageNum={page}&pageSize=20");
    let data = get_json(&url).await?;
    let items = rows_of(&data);
    // py pagecount 口径：本页满 20 条才有下一页。
    let has_more = items.len() >= 20;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(id: &str) -> ApiResult<Value> {
    let book_id = id.trim();
    if book_id.is_empty() {
        return Err(ApiError::BadRequest("云图听书书籍 id 为空".into()));
    }
    let mut episodes: Vec<Value> = Vec::new();
    let mut page: i64 = 1;
    let mut total_page: i64 = 1;
    while page <= total_page && page <= 60 {
        let url =
            format!("{BASE}/getChapters/{SEG}/{book_id}/true/asc?pageSize=200&pageNum={page}");
        let data = get_json(&url).await?;
        let pq = get(&data, "data")
            .and_then(|d| get(d, "pageQuery"))
            .cloned()
            .unwrap_or(Value::Null);
        total_page = {
            let t = int_of(&pq, &["totalPage"]);
            if t == 0 {
                1
            } else {
                t
            }
        };
        if let Some(rows) = get(&pq, "list").and_then(arr_of) {
            for c in rows {
                if !c.is_object() {
                    continue;
                }
                let u = chapter_url(c);
                if u.is_empty() {
                    continue;
                }
                let raw_name = text_of(c, &["name"]);
                let title = if raw_name.is_empty() {
                    format!("第{}章", episodes.len() + 1)
                } else {
                    clean_title(&raw_name)
                };
                episodes.push(episode_json(&u, &title, book_id));
            }
        }
        page += 1;
    }
    let count = episodes.len();
    // py detail 不回书名/封面（vod_name/vod_pic 为空，靠列表卡回退），
    // 照此给空串；extra 的 remarks 为总章数。
    let extra = json!({
        "remarks": format!("{count}章"),
    });
    Ok(json!({
        "id": book_id,
        "title": "",
        "cover": "",
        "synopsis": "",
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // 核心 search 无页码参数，固定第 1 页（py pg 默认 1）。
    let key = urlencode_key(query);
    let url = format!("{BASE}/search/{SEG}/{key}?pageSize=20&pageNum=1");
    let data = get_json(&url).await?;
    let items = rows_of(&data);
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：id 即音频 URL，strip 后以 http 开头直接回。
    let url = video_id.trim();
    if !url.starts_with("http") {
        return Err(ApiError::BadRequest("云图听书该集没有播放地址".into()));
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
    fn classes_count_and_spot_check() {
        assert_eq!(CLASSES.len(), 13);
        assert_eq!(CLASSES[0], ("124", "听见真知"));
        assert_eq!(CLASSES[2], ("126", "广播剧"));
        assert_eq!(CLASSES[11], ("585", "四史专栏"));
        assert_eq!(CLASSES[12], ("571", "远读重洋"));
    }

    #[test]
    fn row_items_chapters_remark_and_skip() {
        let rows = vec![
            json!({"bookId": 101, "bookName": "甲书", "cover": "https://x/a.jpg", "chapters": 42, "anchorName": "某主播"}),
            json!({"bookId": "102", "bookName": "乙书", "cover": "", "anchorName": "乙主播"}),
            json!({"bookName": "无 id 书", "cover": ""}),
            json!({"bookId": null, "bookName": "空 id 书"}),
            json!({"bookId": 103, "bookName": "丙书", "chapters": 0, "anchorName": "丙主播"}),
        ];
        let items = row_items(&rows);
        assert_eq!(items.len(), 3);
        assert_eq!(items[0]["id"], "101");
        assert_eq!(items[0]["title"], "甲书");
        assert_eq!(items[0]["cover"], "https://x/a.jpg");
        assert_eq!(items[0]["remark"], "42章");
        assert_eq!(items[1]["id"], "102");
        assert_eq!(items[1]["remark"], "乙主播");
        // chapters=0 在 py 里为假值，退回主播名。
        assert_eq!(items[2]["remark"], "丙主播");
    }

    #[test]
    fn chapter_url_priority_and_join() {
        // audioUrl 优先。
        assert_eq!(
            chapter_url(&json!({"audioUrl": "https://cdn/x.mp3", "audio": "a/b.mp3"})),
            "https://cdn/x.mp3"
        );
        // 无 audioUrl 时拼七牛基址并去前导 /。
        assert_eq!(
            chapter_url(&json!({"audio": "/a/b.mp3"})),
            "https://qiniustorage.yuntuys.com/a/b.mp3"
        );
        assert_eq!(
            chapter_url(&json!({"audio": "a/b.mp3"})),
            "https://qiniustorage.yuntuys.com/a/b.mp3"
        );
        // 两者皆无回空串。
        assert_eq!(chapter_url(&json!({"name": "第一章"})), "");
        assert_eq!(chapter_url(&json!({"audioUrl": "", "audio": ""})), "");
    }

    #[test]
    fn clean_title_replaces_separators() {
        assert_eq!(clean_title("第1章#开始$下"), "第1章 开始 下");
        assert_eq!(clean_title("  普通章名  "), "普通章名");
    }

    #[test]
    fn urlencode_key_matches_py_quote() {
        assert_eq!(urlencode_key("三体"), "%E4%B8%89%E4%BD%93");
        // py quote 默认 safe='/'：斜杠保留、空格成 %20。
        assert_eq!(urlencode_key("a/b c"), "a/b%20c");
        assert_eq!(urlencode_key("abc-_.~123"), "abc-_.~123");
    }
}
