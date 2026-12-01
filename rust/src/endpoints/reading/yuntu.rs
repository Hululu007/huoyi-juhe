//! 云图听书（open-service.yuntuys.com，云图有声微信端开放接口）。
//!
//! 照搬 py 原文（火蚁 assets/audio_spiders/yuntu.py）：固定 13 个
//! 分类（id 为数字字符串）；目录走 /api/w_ys/book/getBookListByType
//! /{seg}/{分类id}?pageNum&pageSize=20；详情走 getChapters 分页拉
//! 全部章节（pageSize=200、asc、最多 60 页），分集 id 就是音频直链
//! 本身（audioUrl 原样，无则 qiniustorage.yuntuys.com 拼 audio 字段）；
//! 搜索走 /api/w_ys/book/search/{seg}/{关键词}?pageSize=20&pageNum；
//! 取流不调接口，id 是 http 直链就原样回，parse=0 加 UA + Referer 头。
//! seg 令牌为 py __init__ 写死值
//! “wechat:07955551-706c-4259-9aa0-db4627dfca57”，原文照搬。
//! 与 py 的差异：①py 的 _get_json 失败重试 3 次，核心只发一次、
//! 失败直接报错；②py detailContent 的 vod 元数据全空（vod_id/
//! vod_name/vod_pic/vod_content 均为空串，只有集数备注），核心照
//! py 把 title/cover/synopsis 留空，仅 id 回传入的 book_id 以便
//! 分集挂靠；③核心 search 无页码参数，固定取第 1 页；④py 取流
//! 遇非 http id 回空 url，核心改回 BadRequest 报错。

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, text_of, with_query,
};
use crate::error::{ApiError, ApiResult};

const BASE: &str = "https://open-service.yuntuys.com/api/w_ys/book";
/// py __init__ 写死的 seg 令牌，原文照搬。
const SEG: &str = "wechat:07955551-706c-4259-9aa0-db4627dfca57";
const UA: &str = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
const REFERER: &str = "https://yuntuwechat.yuntuys.com/";
const QINIU: &str = "https://qiniustorage.yuntuys.com/";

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

/// py _title：把 # 与 $ 换成空格后去空白。
fn title_clean(text: &str) -> String {
    text.replace('#', " ").replace('$', " ").trim().to_string()
}

/// py urllib.parse.quote 默认口径（safe='/'）：字母数字与 _.-~/ 不编码，
/// 其余字节按 %XX 编码。用于把搜索关键词拼进路径段。
fn path_quote(text: &str) -> String {
    let mut out = String::new();
    for b in text.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'_' | b'.' | b'-' | b'~' | b'/') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// py 章节音频地址：audioUrl 优先，无则七牛前缀拼 audio 字段。
fn chapter_url(c: &Value) -> String {
    let u = text_of(c, &["audioUrl"]);
    if !u.is_empty() {
        return u;
    }
    let audio = text_of(c, &["audio"]);
    if audio.is_empty() {
        return String::new();
    }
    format!("{QINIU}{}", audio.trim_start_matches('/'))
}

async fn get_json(url: &str) -> ApiResult<Value> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Referer", REFERER)
        .header("Origin", "https://yuntuwechat.yuntuys.com")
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

/// py _rows：书行转卡片（备注：有章数显“N章”，否则显主播名）。
fn rows_items(rows: &[Value]) -> Vec<Value> {
    let mut items = Vec::new();
    for b in rows {
        if get(b, "bookId").is_none() {
            continue;
        }
        let bid = text_of(b, &["bookId"]);
        if bid.is_empty() {
            continue;
        }
        let title = text_of(b, &["bookName"]);
        let cover = text_of(b, &["cover"]);
        let chapters = int_of(b, &["chapters"]);
        let remark = if chapters != 0 {
            format!("{chapters}章")
        } else {
            text_of(b, &["anchorName"])
        };
        items.push(item_json(&bid, &title, &cover, &remark));
    }
    items
}

fn rows_of(resp: &Value) -> Vec<Value> {
    let rows = get(resp, "data")
        .and_then(|d| get(d, "list"))
        .and_then(arr_of);
    match rows {
        Some(rows) => rows_items(rows),
        None => Vec::new(),
    }
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CLASSES.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let tid = if category_id.is_empty() {
        CLASSES[0].0
    } else {
        category_id
    };
    let page = if page < 1 { 1 } else { page };
    let url = format!("{BASE}/getBookListByType/{SEG}/{tid}");
    let url = with_query(
        &url,
        &[("pageNum", page.to_string().as_str()), ("pageSize", "20")],
    );
    let resp = get_json(&url).await?;
    let items = rows_of(&resp);
    // py pagecount 口径：本页满 20 条认为还有下一页。
    let has_more = items.len() >= 20;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    // py detailContent：分页拉全部章节（每页 200、最多 60 页），
    // 元数据字段全空，只有集数。
    let mut episodes = Vec::new();
    let mut page: i64 = 1;
    let mut total_page: i64 = 1;
    while page <= total_page && page <= 60 {
        let url = format!("{BASE}/getChapters/{SEG}/{series_id}/true/asc");
        let url = with_query(
            &url,
            &[("pageSize", "200"), ("pageNum", page.to_string().as_str())],
        );
        let resp = get_json(&url).await?;
        let pq = get(&resp, "data")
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
                let u = chapter_url(c);
                if u.is_empty() {
                    continue;
                }
                let raw_title = text_of(c, &["name"]);
                let title = if raw_title.is_empty() {
                    title_clean(&format!("第{}章", episodes.len() + 1))
                } else {
                    title_clean(&raw_title)
                };
                episodes.push(episode_json(&u, &title, series_id));
            }
        }
        page += 1;
    }
    let extra = json!({"remarks": format!("{}章", episodes.len())});
    Ok(json!({
        "id": series_id,
        "title": "",
        "cover": "",
        "synopsis": "",
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent：关键词经 quote 拼进路径；核心无页码，固定第 1 页。
    let url = format!("{BASE}/search/{SEG}/{}", path_quote(query));
    let url = with_query(&url, &[("pageSize", "20"), ("pageNum", "1")]);
    let resp = get_json(&url).await?;
    Ok(json!({"items": rows_of(&resp)}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：分集 id 本身就是音频直链，非 http 直接无地址。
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
    fn quote_matches_py() {
        assert_eq!(path_quote("abc XYZ"), "abc%20XYZ");
        assert_eq!(path_quote("a/b"), "a/b");
        assert_eq!(path_quote("三体"), "%E4%B8%89%E4%BD%93");
    }

    #[test]
    fn chapter_url_fallback() {
        assert_eq!(
            chapter_url(&json!({"audioUrl": "https://x/a.mp3", "audio": "b.mp3"})),
            "https://x/a.mp3"
        );
        assert_eq!(
            chapter_url(&json!({"audio": "/b.mp3"})),
            "https://qiniustorage.yuntuys.com/b.mp3"
        );
        assert_eq!(chapter_url(&json!({})), "");
    }

    #[test]
    fn rows_remark() {
        let rows = vec![
            json!({"bookId": 7, "bookName": "甲", "cover": "c", "chapters": 12, "anchorName": "乙"}),
            json!({"bookId": "8", "bookName": "丙", "chapters": 0, "anchorName": "丁"}),
            json!({"bookName": "无 id"}),
        ];
        let items = rows_items(&rows);
        assert_eq!(items.len(), 2);
        assert_eq!(items[0]["id"], "7");
        assert_eq!(items[0]["remark"], "12章");
        assert_eq!(items[1]["remark"], "丁");
    }
}
