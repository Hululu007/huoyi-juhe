//! 🔞ASMR MOON（asmrmoon.com，成人 ASMR 音声站，AList 式文件接口）。
//!
//! 照搬 py 原文（火蚁 audio_spiders/asmrmoon.py）：站名 py getName 为
//! "ASMR MOON"，本站为成人站、按成人站口径带 🔞。全站走 POST JSON
//! 文件接口：/api/fs/list 列目录、/api/fs/search 搜索、/api/fs/get 取
//! raw_url 直链。分类固定 3 个根目录（中文音声/日韩音声/English，
//! type_id 即目录路径）；目录条目 id 带 "dir:" 前缀、文件条目带
//! "file:" 前缀，目录在 catalog 里按此前缀逐层下钻；媒体判定＝
//! type∈{2,3} 或文件名以音频/视频扩展名结尾；详情对目录递归走树
//! （深度 ≤3、每层只取第 1 页 per_page=200、上限 200 个文件），分集
//! 名为文件名（py 的 rel 恒为相对直接父目录、即文件名本身，#/$
//! 换 _）、分集 id 为文件全路径；单文件详情只有
//! 一集。取流 POST /api/fs/get 拿 data.raw_url，parse=0 加 UA +
//! Referer。
//!
//! 与原版差异：①py _post 带 4 次指数退避重试与 partial 响应兜底，
//! 核心只发一次请求（失败即报错），不做重试；②py searchContent 有
//! 页码，核心 search 无页码参数、固定第 1 页；③py homeVideoContent
//! （首页取中文音声目录前 12 条）核心无对应入口，未移植；④py
//! categoryContent 的 pagecount=max(pages_total, 页码)，译成
//! has_more=页码<pagecount；搜索的 pagecount 口径（满 30 条算有下
//! 一页）在 search 返回形状里无 has_more 字段，未体现。

use serde_json::{json, Value};

use crate::endpoints::drama::{arr_of, category_json, client, episode_json, get, item_json};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://asmrmoon.com";
const UA: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36";

const CATS: [(&str, &str); 3] = [
    ("/中文音声", "中文音声"),
    ("/日韩音声", "日韩音声"),
    ("/English", "English"),
];

const AUDIO_EXT: [&str; 8] = [
    ".mp3", ".flac", ".m4a", ".wav", ".ogg", ".aac", ".opus", ".wma",
];
const VIDEO_EXT: [&str; 8] = [
    ".mp4", ".mkv", ".avi", ".mov", ".flv", ".ts", ".m4v", ".webm",
];

async fn post_json(path: &str, payload: &Value) -> ApiResult<Value> {
    let resp = client()?
        .post(format!("{HOST}{path}"))
        .header("User-Agent", UA)
        .header("Content-Type", "application/json")
        .header("Accept", "application/json")
        .header("Connection", "close")
        .json(payload)
        .send()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let status = resp.status().as_u16();
    if status != 200 {
        return Err(ApiError::Internal(format!("ASMR MOON请求 HTTP {status}")));
    }
    let text = resp
        .text()
        .await
        .map_err(|e| ApiError::Internal(e.to_string()))?;
    let body: Value = serde_json::from_str(&text)?;
    if !body.is_object() {
        return Err(ApiError::Internal("ASMR MOON数据格式无法识别".into()));
    }
    Ok(body)
}

fn str_field(v: &Value, key: &str) -> String {
    match get(v, key) {
        Some(Value::String(s)) => s.clone(),
        Some(Value::Number(n)) => n.to_string(),
        _ => String::new(),
    }
}

fn int_field(v: &Value, key: &str) -> i64 {
    match get(v, key) {
        Some(Value::Number(n)) => n.as_i64().unwrap_or(0),
        Some(Value::String(s)) => s.trim().parse::<i64>().unwrap_or(0),
        _ => 0,
    }
}

fn bool_field(v: &Value, key: &str) -> bool {
    matches!(get(v, key), Some(Value::Bool(true)))
}

/// py _list_dir：回 (条目数组, data 对象)。
async fn list_dir(path: &str, pg: i64, per_page: i64) -> ApiResult<(Vec<Value>, Value)> {
    let resp = post_json(
        "/api/fs/list",
        &json!({"path": path, "page": pg, "per_page": per_page, "refresh": false}),
    )
    .await?;
    let data = get(&resp, "data").cloned().unwrap_or(Value::Null);
    let rows = get(&data, "content")
        .and_then(arr_of)
        .cloned()
        .unwrap_or_default();
    Ok((rows, data))
}

/// py _is_media：目录不是媒体；type 2/3 或媒体扩展名结尾。
fn is_media(entry: &Value) -> bool {
    if bool_field(entry, "is_dir") {
        return false;
    }
    let t = int_field(entry, "type");
    if t == 2 || t == 3 {
        return true;
    }
    let name = str_field(entry, "name").to_lowercase();
    AUDIO_EXT
        .iter()
        .chain(VIDEO_EXT.iter())
        .any(|ext| name.ends_with(ext))
}

/// py _size_str。
fn size_str(size: i64) -> String {
    if size <= 0 {
        return String::new();
    }
    if size >= 1_073_741_824 {
        format!("{:.1}GB", size as f64 / 1_073_741_824.0)
    } else if size >= 1_048_576 {
        format!("{:.1}MB", size as f64 / 1_048_576.0)
    } else if size >= 1024 {
        format!("{}KB", size / 1024)
    } else {
        format!("{size}B")
    }
}

fn join_path(parent: &str, name: &str) -> String {
    format!("{}/{}", parent.trim_end_matches('/'), name)
}

/// py _card。
fn card(entry: &Value, parent: &str) -> Value {
    let name = str_field(entry, "name");
    let path = join_path(parent, &name);
    if bool_field(entry, "is_dir") {
        item_json(&format!("dir:{path}"), &name, "", "")
    } else {
        item_json(
            &format!("file:{path}"),
            &name,
            "",
            &size_str(int_field(entry, "size")),
        )
    }
}

/// py _walk_files：递归收集 (相对名, 全路径)，深度 ≤3、上限 cap。
fn walk_files<'a>(
    path: &'a str,
    depth: usize,
    cap: usize,
) -> std::pin::Pin<Box<dyn std::future::Future<Output = Vec<(String, String)>> + Send + 'a>> {
    Box::pin(async move {
        let mut out: Vec<(String, String)> = Vec::new();
        if depth > 3 || out.len() >= cap {
            return out;
        }
        let (entries, _) = match list_dir(path, 1, 200).await {
            Ok(v) => v,
            Err(_) => return out,
        };
        let base = path.trim_end_matches('/');
        for e in &entries {
            if out.len() >= cap {
                break;
            }
            let name = str_field(e, "name");
            let child = join_path(path, &name);
            if bool_field(e, "is_dir") {
                // py 的 rel 恒为相对直接父目录（即文件名本身），递归
                // 结果原样并入、不拼目录前缀。
                let sub = walk_files(&child, depth + 1, cap - out.len()).await;
                out.extend(sub);
            } else if is_media(e) {
                let rel = child[base.len() + 1..].to_string();
                out.push((rel, child));
            }
        }
        out
    })
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATS.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let pg = if page < 1 { 1 } else { page };
    let raw = category_id.strip_prefix("dir:").unwrap_or(category_id);
    let path = if raw.starts_with('/') {
        raw.to_string()
    } else {
        format!("/{raw}")
    };
    let (entries, data) = list_dir(&path, pg, 30).await?;
    let items: Vec<Value> = entries
        .iter()
        .filter(|e| bool_field(e, "is_dir") || is_media(e))
        .map(|e| card(e, &path))
        .collect();
    let mut pagecount = int_field(&data, "pages_total");
    if pagecount == 0 {
        pagecount = pg;
    }
    if pagecount < pg {
        pagecount = pg;
    }
    Ok(json!({"items": items, "has_more": pg < pagecount}))
}

pub(crate) async fn detail(series_id: &str) -> ApiResult<Value> {
    if let Some(path) = series_id.strip_prefix("file:") {
        let name = path.rsplit('/').next().unwrap_or(path).to_string();
        return Ok(json!({
            "id": series_id,
            "title": name,
            "cover": "",
            "synopsis": path,
            "extra": {},
            "episodes": [episode_json(path, &name, series_id)],
        }));
    }
    let raw = series_id.strip_prefix("dir:").unwrap_or(series_id);
    let path = if raw.starts_with('/') {
        raw.to_string()
    } else {
        format!("/{raw}")
    };
    let name = path
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or(&path)
        .to_string();
    let files = walk_files(&path, 0, 200).await;
    let episodes: Vec<Value> = files
        .iter()
        .map(|(rel, child)| {
            let ep_name = rel.replace('#', "_").replace('$', "_");
            episode_json(child, &ep_name, series_id)
        })
        .collect();
    let remarks = if files.is_empty() {
        String::new()
    } else {
        format!("{}首", files.len())
    };
    Ok(json!({
        "id": format!("dir:{path}"),
        "title": name,
        "cover": "",
        "synopsis": path,
        "extra": {"remarks": remarks},
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    let kw = query.trim();
    if kw.is_empty() {
        return Ok(json!({"items": []}));
    }
    let resp = post_json(
        "/api/fs/search",
        &json!({"parent": "/", "keywords": kw, "scope": 0, "page": 1, "per_page": 30}),
    )
    .await?;
    let rows = get(&resp, "data")
        .and_then(|d| get(d, "content"))
        .and_then(arr_of)
        .cloned()
        .unwrap_or_default();
    let mut items = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for e in &rows {
        let parent = str_field(e, "parent");
        let name = str_field(e, "name");
        let path = join_path(&parent, &name);
        if !seen.insert(path.clone()) {
            continue;
        }
        if bool_field(e, "is_dir") {
            items.push(item_json(&format!("dir:{path}"), &name, "", &parent));
        } else if is_media(e) {
            items.push(item_json(
                &format!("file:{path}"),
                &name,
                "",
                &size_str(int_field(e, "size")),
            ));
        }
    }
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    let path = video_id.strip_prefix("file:").unwrap_or(video_id).trim();
    if path.is_empty() {
        return Err(ApiError::BadRequest("ASMR MOON该集没有播放地址".into()));
    }
    let resp = post_json("/api/fs/get", &json!({"path": path, "password": ""})).await?;
    let url = get(&resp, "data")
        .map(|d| str_field(d, "raw_url"))
        .unwrap_or_default();
    if url.is_empty() {
        return Err(ApiError::Internal(format!(
            "ASMR MOON未取到播放地址 {path}"
        )));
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
    fn size_str_rules() {
        assert_eq!(size_str(0), "");
        assert_eq!(size_str(512), "512B");
        assert_eq!(size_str(2048), "2KB");
        assert_eq!(size_str(1_572_864), "1.5MB");
        assert_eq!(size_str(1_610_612_736), "1.5GB");
    }

    #[test]
    fn media_rules() {
        let dir = json!({"name": "x.mp3", "is_dir": true, "type": 2});
        assert!(!is_media(&dir));
        let typed = json!({"name": "x.bin", "is_dir": false, "type": 3});
        assert!(is_media(&typed));
        let by_ext = json!({"name": "A.FLAC", "is_dir": false, "type": 1});
        assert!(is_media(&by_ext));
        let plain = json!({"name": "a.txt", "is_dir": false, "type": 1});
        assert!(!is_media(&plain));
    }

    #[test]
    fn card_prefixes() {
        let d = json!({"name": "专辑", "is_dir": true});
        let c = card(&d, "/中文音声");
        assert_eq!(c["id"], "dir:/中文音声/专辑");
        let f = json!({"name": "a.mp3", "is_dir": false, "size": 2048});
        let c = card(&f, "/中文音声");
        assert_eq!(c["id"], "file:/中文音声/a.mp3");
        assert_eq!(c["remark"], "2KB");
    }
}
