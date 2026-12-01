//! 博看听书（api.bookan.com.cn 目录/详情，es.bookan.com.cn 搜索）。
//!
//! 照搬 py 原文（火蚁 assets/audio_spiders/bookan.py）：固定 17 个
//! 分类（id 为数字字符串）；目录走 api /voice/book/list
//! （instance_id=25304 + category_id + page + num=24）；详情走
//! /voice/album/units 分页拉全部单集（num=200、order=1、最多 60 页），
//! 分集 id 就是音频直链本身（file 字段 http:// 先升级 https://、
//! 非 https:// 开头跳过）；搜索走 es /api/v3/voice/book
//! （instanceId=25304 + keyword + pageNum + limitNum=20），行解析与
//! 目录共用同一套（data.list、extra 里取 author/narrator）；取流不调
//! 接口，id 是 http 直链就原样回，parse=0 加 UA + Referer 头。
//! 与 py 的差异：①py 的 _get_json 失败重试 2 次（超时 75 秒），
//! 核心只发一次、失败直接报错；②py detailContent 只回专辑名与
//! 集数，封面/简介本就没有，核心照 py 留空，title 取各页 data 的
//! album_name（无则 name）；③核心 search 无页码参数，固定取第 1 页；
//! ④py 取流遇非 http id 回空 url，核心改回 BadRequest 报错。

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, text_of, with_query,
};
use crate::error::{ApiError, ApiResult};

const API: &str = "https://api.bookan.com.cn";
const SEARCH_API: &str = "https://es.bookan.com.cn";
const UA: &str = "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";
const REFERER: &str = "https://voicewk.bookan.com.cn/25303/index";
const INSTANCE_ID: &str = "25304";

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

/// py _title：把 # 与 $ 换成空格后去空白。
fn title_clean(text: &str) -> String {
    text.replace('#', " ").replace('$', " ").trim().to_string()
}

/// py detailContent 的单集地址处理：http:// 升级 https://，
/// 最终不是 https:// 开头返回空（该集跳过）。
fn unit_url(file: &str) -> String {
    let f = if let Some(rest) = file.strip_prefix("http://") {
        format!("https://{rest}")
    } else {
        file.to_string()
    };
    if f.starts_with("https://") {
        f
    } else {
        String::new()
    }
}

async fn get_json(url: &str) -> ApiResult<Value> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Referer", REFERER)
        .header("Origin", "https://voicewk.bookan.com.cn")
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
    let body: Value = serde_json::from_str(&text)?;
    if !body.is_object() {
        return Err(ApiError::Internal("博看听书数据格式无法识别".into()));
    }
    Ok(body)
}

/// py _rows：书行转卡片（备注：有总集数显“N集”，否则显 extra.narrator）。
fn rows_items(rows: &[Value]) -> Vec<Value> {
    let mut items = Vec::new();
    for b in rows {
        if get(b, "id").is_none() {
            continue;
        }
        let bid = text_of(b, &["id"]);
        if bid.is_empty() {
            continue;
        }
        let title = text_of(b, &["name"]);
        let cover = text_of(b, &["cover"]);
        let total = int_of(b, &["total"]);
        let remark = if total != 0 {
            format!("{total}集")
        } else {
            let ex = get(b, "extra").cloned().unwrap_or(Value::Null);
            text_of(&ex, &["narrator"])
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
    let url = format!("{API}/voice/book/list");
    let url = with_query(
        &url,
        &[
            ("instance_id", INSTANCE_ID),
            ("page", page.to_string().as_str()),
            ("category_id", tid),
            ("num", "24"),
        ],
    );
    let resp = get_json(&url).await?;
    let items = rows_of(&resp);
    // py pagecount 口径：本页满 24 条认为还有下一页。
    let has_more = items.len() >= 24;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    // py detailContent：分页拉全部单集（每页 200、最多 60 页），
    // 只取专辑名与集数，封面/简介原本就没有。
    let mut episodes = Vec::new();
    let mut album_name = String::new();
    let mut page: i64 = 1;
    let mut last_page: i64 = 1;
    while page <= last_page && page <= 60 {
        let url = format!("{API}/voice/album/units");
        let url = with_query(
            &url,
            &[
                ("album_id", series_id),
                ("page", page.to_string().as_str()),
                ("num", "200"),
                ("order", "1"),
            ],
        );
        let resp = get_json(&url).await?;
        let d = get(&resp, "data").cloned().unwrap_or(Value::Null);
        if album_name.is_empty() {
            album_name = text_of(&d, &["album_name", "name"]);
        }
        last_page = {
            let t = int_of(&d, &["last_page"]);
            if t == 0 {
                1
            } else {
                t
            }
        };
        if let Some(rows) = get(&d, "list").and_then(arr_of) {
            for c in rows {
                let u = unit_url(&text_of(c, &["file"]));
                if u.is_empty() {
                    continue;
                }
                let raw_title = text_of(c, &["title"]);
                let title = if raw_title.is_empty() {
                    title_clean(&format!("第{}集", episodes.len() + 1))
                } else {
                    title_clean(&raw_title)
                };
                episodes.push(episode_json(&u, &title, series_id));
            }
        }
        page += 1;
    }
    let extra = json!({"remarks": format!("{}集", episodes.len())});
    Ok(json!({
        "id": series_id,
        "title": album_name,
        "cover": "",
        "synopsis": "",
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent：走 es 搜索 host；核心无页码，固定第 1 页。
    let url = format!("{SEARCH_API}/api/v3/voice/book");
    let url = with_query(
        &url,
        &[
            ("instanceId", INSTANCE_ID),
            ("keyword", query),
            ("pageNum", "1"),
            ("limitNum", "20"),
        ],
    );
    let resp = get_json(&url).await?;
    Ok(json!({"items": rows_of(&resp)}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：分集 id 本身就是音频直链，非 http 直接无地址。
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
    fn unit_url_upgrade() {
        assert_eq!(unit_url("http://a/b.mp3"), "https://a/b.mp3");
        assert_eq!(unit_url("https://a/b.mp3"), "https://a/b.mp3");
        assert_eq!(unit_url("ftp://a/b.mp3"), "");
        assert_eq!(unit_url(""), "");
    }

    #[test]
    fn rows_remark() {
        let rows = vec![
            json!({"id": 3, "name": "甲", "cover": "c", "total": 9, "extra": {"narrator": "乙", "author": "丙"}}),
            json!({"id": "4", "name": "丁", "total": 0, "extra": {"narrator": "戊"}}),
            json!({"name": "无 id"}),
        ];
        let items = rows_items(&rows);
        assert_eq!(items.len(), 2);
        assert_eq!(items[0]["id"], "3");
        assert_eq!(items[0]["remark"], "9集");
        assert_eq!(items[1]["remark"], "戊");
    }
}
