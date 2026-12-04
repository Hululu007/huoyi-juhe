//! ASMR MOON（asmrmoon，https://asmrmoon.com，成人听书 AList 式文件站）。
//!
//! 源文件：火蚁TV `assets/audio_spiders/asmrmoon.py`（Spider 类），
//! 本模块逐字对照其逻辑移植，不改写口径：
//! - 传输：POST JSON 到 `/api/fs/list`、`/api/fs/search`、
//!   `/api/fs/get`，头带 py `_ua` 的 User-Agent、Content-Type
//!   application/json、Accept application/json。
//! - 分类：py `_cats` 固定 3 个目录（/中文音声、/日韩音声、
//!   /English），id＝路径、name＝同名，对应 `categories()`。
//! - 目录：py `categoryContent` → `catalog()`（per_page=30，条目
//!   只收目录与 `_is_media` 媒体文件；卡 id 目录 `dir:<完整路径>`、
//!   文件 `file:<完整路径>`；文件备注为 `_size_str` 大小串）。
//! - 详情：py `detailContent` → `detail()`。`file:` 单集直挂；
//!   `dir:`/裸路径走 py `_walk_files` 递归列目录（深度 ≤3、
//!   per_page=200 只取第 1 页、累计上限 200 个媒体文件），集标题
//!   里的 `#`、`$` 按 py 口径换成 `_`。
//! - 搜索：py `searchContent` → `search()`（parent="/"、scope=0；
//!   核心 search 无页码参数，固定 page=1，对应 py pg 默认 1）。
//! - 取流：py `playerContent` → `play()`（`/api/fs/get` 取
//!   `data.raw_url` 直链，头带 UA + Referer 站根）。
//!
//! 已知偏差（登记）：py `_post` 重试 4 次（共 5 次尝试）带指数
//! 退避（1<<attempt 秒），且能用 HTTP 异常携带的 partial 残包抢救
//! 解析；reqwest 没有 partial 抢救能力，本模块实现为最多 3 次
//! 尝试、短退避（300/600 毫秒，均 ≤1 秒），失败即如实报错。

use std::collections::HashSet;

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, int_of, item_json, text_of,
};
use crate::error::{ApiError, ApiResult};

const BASE: &str = "https://asmrmoon.com";
const UA: &str = "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0 Mobile Safari/537.36";

/// py `_cats`：(type_id 路径, type_name)，id 与 name 同为目录路径/名。
const CATS: [(&str, &str); 3] = [
    ("/中文音声", "中文音声"),
    ("/日韩音声", "日韩音声"),
    ("/English", "English"),
];

/// py `_audio_ext`。
const AUDIO_EXT: [&str; 8] = [
    ".mp3", ".flac", ".m4a", ".wav", ".ogg", ".aac", ".opus", ".wma",
];

/// py `_video_ext`。
const VIDEO_EXT: [&str; 8] = [
    ".mp4", ".mkv", ".avi", ".mov", ".flv", ".ts", ".m4v", ".webm",
];

/// drama 公共助手没有 bool_of，按听友模块的同款口径本地定义。
fn bool_of(v: &Value) -> bool {
    match v {
        Value::Bool(b) => *b,
        Value::String(s) => s == "true" || s == "1",
        Value::Number(n) => n.as_i64().is_some_and(|i| i != 0),
        _ => false,
    }
}

/// py `_post`：POST JSON，最多 3 次尝试、短退避（见文件头偏差登记）。
async fn post_json(path: &str, payload: &Value) -> ApiResult<Value> {
    let url = format!("{BASE}{path}");
    let mut last_err: Option<ApiError> = None;
    for attempt in 0..3 {
        let tried = async {
            let resp = client()?
                .post(&url)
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
            let body: Value = serde_json::from_str(&text)
                .map_err(|_| ApiError::Internal("ASMR MOON数据格式无法识别".into()))?;
            if !body.is_object() {
                return Err(ApiError::Internal("ASMR MOON数据格式无法识别".into()));
            }
            Ok(body)
        }
        .await;
        match tried {
            Ok(body) => return Ok(body),
            Err(e) => {
                last_err = Some(e);
                if attempt < 2 {
                    tokio::time::sleep(std::time::Duration::from_millis(
                        300 * (attempt as u64 + 1),
                    ))
                    .await;
                }
            }
        }
    }
    Err(last_err.unwrap_or_else(|| ApiError::Internal("ASMR MOON请求失败".into())))
}

/// py `_list_dir`：返回 (content 条目, data 对象)。
async fn list_dir(path: &str, page: i64, per_page: i64) -> ApiResult<(Vec<Value>, Value)> {
    let resp = post_json(
        "/api/fs/list",
        &json!({"path": path, "page": page, "per_page": per_page, "refresh": false}),
    )
    .await?;
    let data = get(&resp, "data").cloned().unwrap_or(Value::Null);
    let entries = get(&data, "content")
        .and_then(arr_of)
        .cloned()
        .unwrap_or_default();
    Ok((entries, data))
}

/// py `_is_media`：目录恒 false；type∈{2,3} 或文件名（小写）以
/// 音频/视频扩展名结尾。
fn is_media(is_dir: bool, typ: i64, name: &str) -> bool {
    if is_dir {
        return false;
    }
    if typ == 2 || typ == 3 {
        return true;
    }
    let lower = name.to_lowercase();
    AUDIO_EXT
        .iter()
        .chain(VIDEO_EXT.iter())
        .any(|ext| lower.ends_with(ext))
}

fn entry_is_dir(entry: &Value) -> bool {
    get(entry, "is_dir").is_some_and(bool_of)
}

fn entry_is_media(entry: &Value) -> bool {
    is_media(
        entry_is_dir(entry),
        int_of(entry, &["type"]),
        &text_of(entry, &["name"]),
    )
}

/// py `_size_str`：GB/MB 一位小数，KB/B 整数；≤0 或取不到给空串。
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

/// py 路径拼装：`parent.rstrip("/") + "/" + name`。
fn join_path(parent: &str, name: &str) -> String {
    format!("{}/{name}", parent.trim_end_matches('/'))
}

/// py categoryContent 的 tid 归一：先剥 `dir:` 前缀，无前导 `/` 补上。
fn normalize_dir_path(tid: &str) -> String {
    let path = tid.strip_prefix("dir:").unwrap_or(tid);
    if path.starts_with('/') {
        path.to_string()
    } else {
        format!("/{path}")
    }
}

/// py `_card` + searchContent 的目录卡：目录 remark 由调用方给
/// （目录列表给空串、搜索给 parent），文件 remark 恒为大小串。
fn entry_item(entry: &Value, parent: &str, dir_remark: &str) -> Option<Value> {
    let name = text_of(entry, &["name"]);
    let path = join_path(parent, &name);
    if entry_is_dir(entry) {
        Some(item_json(&format!("dir:{path}"), &name, "", dir_remark))
    } else if entry_is_media(entry) {
        let remark = size_str(int_of(entry, &["size"]));
        Some(item_json(&format!("file:{path}"), &name, "", &remark))
    } else {
        None
    }
}

/// py `_walk_files` 里 rel 的算法：child 相对当前层目录 path 的余段
/// （`child[len(path.rstrip("/")) + 1:]`）。
fn rel_name(frame_path: &str, child: &str) -> String {
    let base = frame_path.trim_end_matches('/');
    child.get(base.len() + 1..).unwrap_or(child).to_string()
}

/// py detailContent 的集名处理：`#`、`$` 换成 `_`。
fn ep_title(rel: &str) -> String {
    rel.replace('#', "_").replace('$', "_")
}

enum WalkWork {
    List(String, i64),
    Emit(String, String),
}

/// py `_walk_files`：递归列目录（深度 ≤3、每层 per_page=200 只取
/// 第 1 页、累计 cap 200 个媒体文件），列目录失败静默跳过（py 的
/// try/except 返回已收集结果）。用显式工作栈保持 py 的深度优先、
/// 条目原序遍历顺序。返回 (相对名, 完整路径) 列表。
async fn walk_files(root: &str) -> Vec<(String, String)> {
    const CAP: usize = 200;
    let mut out: Vec<(String, String)> = Vec::new();
    let mut stack: Vec<WalkWork> = vec![WalkWork::List(root.to_string(), 0)];
    while let Some(work) = stack.pop() {
        match work {
            WalkWork::Emit(rel, child) => {
                if out.len() < CAP {
                    out.push((rel, child));
                }
            }
            WalkWork::List(path, depth) => {
                if depth > 3 || out.len() >= CAP {
                    continue;
                }
                let Ok((entries, _)) = list_dir(&path, 1, 200).await else {
                    continue;
                };
                // 逆序压栈，出栈顺序即 py 的条目原序（目录当场下钻）。
                let mut pending: Vec<WalkWork> = Vec::new();
                for e in &entries {
                    if out.len() + pending_emit_count(&pending) >= CAP {
                        break;
                    }
                    let name = text_of(e, &["name"]);
                    let child = join_path(&path, &name);
                    if entry_is_dir(e) {
                        pending.push(WalkWork::List(child, depth + 1));
                    } else if entry_is_media(e) {
                        let rel = rel_name(&path, &child);
                        pending.push(WalkWork::Emit(rel, child));
                    }
                }
                for item in pending.into_iter().rev() {
                    stack.push(item);
                }
            }
        }
    }
    out
}

fn pending_emit_count(pending: &[WalkWork]) -> usize {
    pending
        .iter()
        .filter(|w| matches!(w, WalkWork::Emit(_, _)))
        .count()
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(
        json!({"categories": CATS.iter().map(|(id, name)| category_json(id, name)).collect::<Vec<_>>()}),
    )
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    let page = if page < 1 { 1 } else { page };
    let path = normalize_dir_path(category_id);
    let (entries, data) = list_dir(&path, page, 30).await?;
    let items: Vec<Value> = entries
        .iter()
        .filter_map(|e| entry_item(e, &path, ""))
        .collect();
    // py 口径：pagecount = max(int(data.pages_total or pg), pg)，
    // has_more 即 pagecount > page；取不到 pages_total 时 py 的
    // pagecount 兜底等于 pg（has_more=false），int_of 缺失回 0
    // 同样给出 false，两边一致。
    let pages_total = int_of(&data, &["pages_total"]);
    let has_more = pages_total > page;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(id: &str) -> ApiResult<Value> {
    // py detailContent ①：file:<path> → 单集，标题＝文件名，
    // vod_content＝path。
    if let Some(path) = id.strip_prefix("file:") {
        let name = path.rsplit('/').next().unwrap_or(path).to_string();
        let title = ep_title(&name);
        return Ok(json!({
            "id": id,
            "title": name,
            "cover": "",
            "synopsis": path,
            "extra": {"remarks": ""},
            "episodes": [episode_json(path, &title, id)],
        }));
    }
    // py detailContent ②：dir:<path> 或裸路径 → walk 递归收集。
    let path = normalize_dir_path(id);
    let name = path
        .trim_end_matches('/')
        .rsplit('/')
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or(&path)
        .to_string();
    let files = walk_files(&path).await;
    let series_id = format!("dir:{path}");
    let episodes: Vec<Value> = files
        .iter()
        .map(|(rel, child)| episode_json(child, &ep_title(rel), &series_id))
        .collect();
    let remarks = if files.is_empty() {
        String::new()
    } else {
        format!("{}首", files.len())
    };
    Ok(json!({
        "id": series_id,
        "title": name,
        "cover": "",
        "synopsis": path,
        "extra": {"remarks": remarks},
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent：parent="/"、scope=0；核心 search 无页码
    // 参数，固定 page=1（py pg 默认 1）。
    let resp = post_json(
        "/api/fs/search",
        &json!({"parent": "/", "keywords": query, "scope": 0, "page": 1, "per_page": 30}),
    )
    .await?;
    let rows = get(&resp, "data")
        .and_then(|d| get(d, "content"))
        .and_then(arr_of);
    let mut seen: HashSet<String> = HashSet::new();
    let mut items: Vec<Value> = Vec::new();
    if let Some(rows) = rows {
        for e in rows {
            let parent = text_of(e, &["parent"]);
            let name = text_of(e, &["name"]);
            let path = join_path(&parent, &name);
            if !seen.insert(path) {
                continue;
            }
            // py 搜索卡：目录 remark=parent，文件 remark=大小串。
            if let Some(item) = entry_item(e, &parent, &parent) {
                items.push(item);
            }
        }
    }
    Ok(json!({"items": items}))
}

pub(crate) async fn play(video_id: &str) -> ApiResult<Value> {
    // py playerContent：剥 file: 前缀后 /api/fs/get 取 raw_url。
    let path = video_id.strip_prefix("file:").unwrap_or(video_id);
    let resp = post_json("/api/fs/get", &json!({"path": path, "password": ""})).await?;
    let url = get(&resp, "data")
        .map(|d| text_of(d, &["raw_url"]))
        .unwrap_or_default();
    if url.is_empty() {
        return Err(ApiError::Internal(format!(
            "ASMR MOON未返回播放地址：{path}"
        )));
    }
    Ok(json!({
        "url": url,
        "header": {"User-Agent": UA, "Referer": format!("{BASE}/")},
    }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn size_str_cases() {
        assert_eq!(size_str(0), "");
        assert_eq!(size_str(-5), "");
        assert_eq!(size_str(500), "500B");
        assert_eq!(size_str(1023), "1023B");
        assert_eq!(size_str(2048), "2KB");
        assert_eq!(size_str(1_572_864), "1.5MB");
        assert_eq!(size_str(2_147_483_648), "2.0GB");
    }

    #[test]
    fn is_media_cases() {
        // 目录恒 false，哪怕 type 对、扩展名对。
        assert!(!is_media(true, 2, "a.mp3"));
        // type 2/3 直接算媒体。
        assert!(is_media(false, 2, "a.txt"));
        assert!(is_media(false, 3, "a"));
        // 扩展名兜底，大小写不敏感，音频视频都算。
        assert!(is_media(false, 1, "A.MP3"));
        assert!(is_media(false, 0, "b.mkv"));
        assert!(!is_media(false, 1, "c.txt"));
        assert!(!is_media(false, 0, "noext"));
    }

    #[test]
    fn join_path_cases() {
        assert_eq!(join_path("/", "a.mp3"), "/a.mp3");
        assert_eq!(join_path("/中文音声", "b.mp3"), "/中文音声/b.mp3");
        assert_eq!(join_path("/中文音声/", "b.mp3"), "/中文音声/b.mp3");
    }

    #[test]
    fn normalize_dir_path_cases() {
        assert_eq!(normalize_dir_path("dir:/中文音声"), "/中文音声");
        assert_eq!(normalize_dir_path("/日韩音声"), "/日韩音声");
        assert_eq!(normalize_dir_path("English"), "/English");
        assert_eq!(normalize_dir_path("dir:English"), "/English");
    }

    #[test]
    fn rel_name_cases() {
        // py 口径：相对当前层目录，嵌套文件的相对名只剩本层余段。
        assert_eq!(rel_name("/中文音声", "/中文音声/a.mp3"), "a.mp3");
        assert_eq!(rel_name("/中文音声/合集", "/中文音声/合集/b.mp3"), "b.mp3");
        assert_eq!(rel_name("/中文音声/", "/中文音声/a.mp3"), "a.mp3");
    }

    #[test]
    fn ep_title_replaces_separators() {
        assert_eq!(ep_title("a#b$c.mp3"), "a_b_c.mp3");
        assert_eq!(ep_title("普通标题.mp3"), "普通标题.mp3");
    }

    #[test]
    fn entry_item_cards() {
        let dir = json!({"name": "合集", "is_dir": true, "type": 1, "size": 0});
        let item = entry_item(&dir, "/中文音声", "").unwrap();
        assert_eq!(item["id"], "dir:/中文音声/合集");
        assert_eq!(item["title"], "合集");
        assert_eq!(item["remark"], "");

        let file = json!({"name": "a.mp3", "is_dir": false, "type": 2, "size": 2048});
        let item = entry_item(&file, "/中文音声", "").unwrap();
        assert_eq!(item["id"], "file:/中文音声/a.mp3");
        assert_eq!(item["remark"], "2KB");

        // 非媒体文件不转卡。
        let txt = json!({"name": "说明.txt", "is_dir": false, "type": 1, "size": 10});
        assert!(entry_item(&txt, "/中文音声", "").is_none());

        // 搜索口径：目录 remark=parent。
        let item = entry_item(&dir, "/中文音声", "/中文音声").unwrap();
        assert_eq!(item["remark"], "/中文音声");
    }
}
