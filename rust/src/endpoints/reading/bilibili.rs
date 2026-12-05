//! 哔哩哔哩听书（bilibili，接口 host api.bilibili.com）。
//!
//! 源文件：火蚁TV `assets/audio_spiders/bilibili.py` 的 `Spider`
//! 类，本模块逐项照其逻辑移植，不改写取数口径。
//!
//! 函数与 py 的对应关系：
//! - `categories` ← `homeContent` 的 `class`：py `classes` 六个关键词
//!   （有声小说/广播剧/评书/相声/英文有声书/同人音声），type_id 与
//!   type_name 都是关键词本身。
//! - `catalog` ← `categoryContent` → `_list(keyword=分类名, page)`：
//!   GET `/x/web-interface/search/type?search_type=video&keyword=&page=`；
//!   卡片取 bvid→id、title 去 HTML 标签→title、pic（`//` 开头补
//!   `https:`）→cover、duration→remark。
//! - `search` ← `searchContent` → 同一个 `_list(keyword=query)`；核心
//!   search 无页码参数，固定第 1 页（与 tingyou 同处理）。
//! - `detail` ← `detailContent`：GET `/x/web-interface/view?bvid=`；
//!   分集取 `data.pages` 每项一条，video_id 为“bvid|cid”，标题取
//!   part（缺省“第N集”）；extra 放 author（`owner.name`）与
//!   remarks（“N集”）；简介取 desc 去标签。
//! - `play` ← `playerContent`：GET `/x/player/playurl?bvid=&cid=&
//!   fnval=16&fourk=0&otype=json`；url 先取 `dash.audio[0]` 的
//!   baseUrl（或 base_url），无则退 `durl[0].url`，再无则报错；
//!   header 带 UA 与 Referer（py 的 parse=0 直链口径）。
//!
//! 适配点：
//! - has_more：py `categoryContent` 满 20 条时 pagecount=page+1，本
//!   模块按此口径给 has_more = 本页条数 >= 20。
//! - `_get_json` 的重试 3 次：本地 `get_json` 同样最多尝试 3 次，
//!   不加长睡眠，3 次全败如实报错（py 是抛最后一个异常，核心里转
//!   成带站名前缀的中文 Internal 错误）。
//! - 集标题清洗走 py `_title` 口径：先去 HTML 标签，再把 `#`、`$`
//!   换成空格并 trim；列表标题与详情简介走 py `_clean` 口径（去标
//!   签不补空格，与本站 py 原文一致）。
//! - detail 的 remarks 按 py 原文数 `pages` 总条数（含无 cid 被跳
//!   过的分集），不是实际生成的 episodes 条数。
//! - 请求头与 py `self.headers` 逐项一致，含固定 buvid3 Cookie；
//!   传输用影视区共用的 `drama::client()`（20 秒超时）。

use serde_json::{json, Value};

use crate::endpoints::drama::{
    arr_of, category_json, client, episode_json, get, item_json, str_of, text_of, with_query,
};
use crate::error::{ApiError, ApiResult};

const HOST: &str = "https://api.bilibili.com";
const UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36";
const REFERER: &str = "https://www.bilibili.com/";
const ORIGIN: &str = "https://www.bilibili.com";
const COOKIE: &str = "buvid3=7A75A498-7E2F-45B9-8684-4A8D9CFEE322infoc";
const ACCEPT: &str = "application/json, text/plain, */*";

/// py `classes`：六个关键词，type_id 与 type_name 都是关键词本身。
const CLASSES: [&str; 6] = [
    "有声小说",
    "广播剧",
    "评书",
    "相声",
    "英文有声书",
    "同人音声",
];

/// 单次请求（py `_get_json` 的一次尝试）：请求头与 py
/// `self.headers` 逐项一致。
async fn get_json_once(url: &str) -> ApiResult<Value> {
    let resp = client()?
        .get(url)
        .header("User-Agent", UA)
        .header("Referer", REFERER)
        .header("Origin", ORIGIN)
        .header("Cookie", COOKIE)
        .header("Accept", ACCEPT)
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

/// py `_get_json`：最多尝试 3 次（无长睡眠），全败报最后一次错误。
async fn get_json(path: &str, params: &[(&str, &str)]) -> ApiResult<Value> {
    let url = with_query(&format!("{HOST}{path}"), params);
    let mut last_err: Option<ApiError> = None;
    for _ in 0..3 {
        match get_json_once(&url).await {
            Ok(body) => return Ok(body),
            Err(e) => last_err = Some(e),
        }
    }
    Err(last_err.unwrap_or_else(|| ApiError::Internal("哔哩哔哩听书请求失败".into())))
}

/// py `_clean`：`re.sub(r"<[^>]+>", "", text)` 后 strip（去标签不
/// 补空格；没有配对 `>` 的 `<` 不是标签，原样保留，与正则一致）。
fn clean(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    let mut rest = raw;
    loop {
        match rest.find('<') {
            None => {
                out.push_str(rest);
                break;
            }
            Some(start) => {
                out.push_str(&rest[..start]);
                let after = &rest[start..];
                match after.find('>') {
                    Some(end) => rest = &after[end + 1..],
                    None => {
                        out.push_str(after);
                        break;
                    }
                }
            }
        }
    }
    out.trim().to_string()
}

/// py `_title`：先 `_clean`，再把 `#`、`$` 换成空格并 trim。
fn title_clean(raw: &str) -> String {
    clean(raw)
        .replace('#', " ")
        .replace('$', " ")
        .trim()
        .to_string()
}

/// py `_list` 的封面口径：`//` 开头补 `https:`，其余原样。
fn fix_pic(pic: &str) -> String {
    if let Some(rest) = pic.strip_prefix("//") {
        format!("https://{rest}")
    } else {
        pic.to_string()
    }
}

/// 搜索结果行转卡片（py `_list` 一行）：无 bvid 的行跳过。
fn row_to_item(r: &Value) -> Option<Value> {
    let bvid = text_of(r, &["bvid"]);
    if bvid.is_empty() {
        return None;
    }
    let title = clean(&text_of(r, &["title"]));
    let cover = fix_pic(&text_of(r, &["pic"]));
    let remark = text_of(r, &["duration"]);
    Some(item_json(&bvid, &title, &cover, &remark))
}

/// py `_list(keyword, page)`：搜索接口既作分类目录也作搜索。
async fn list(keyword: &str, page: i64) -> ApiResult<Vec<Value>> {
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
    let mut items = Vec::new();
    if let Some(rows) = rows {
        for r in rows {
            if let Some(item) = row_to_item(r) {
                items.push(item);
            }
        }
    }
    Ok(items)
}

pub(crate) async fn categories() -> ApiResult<Value> {
    Ok(json!({"categories": CLASSES.iter().map(|c| category_json(c, c)).collect::<Vec<_>>()}))
}

pub(crate) async fn catalog(category_id: &str, page: i64) -> ApiResult<Value> {
    // py categoryContent：tid 为空时用 classes[0]（有声小说）。
    let keyword = if category_id.is_empty() {
        CLASSES[0]
    } else {
        category_id
    };
    let page = if page < 1 { 1 } else { page };
    let items = list(keyword, page).await?;
    // py 口径：满 20 条视为有下页（pagecount=page+1）。
    let has_more = items.len() >= 20;
    Ok(json!({"items": items, "has_more": has_more}))
}

pub(crate) async fn detail(id: &str) -> ApiResult<Value> {
    let bvid = id.trim();
    if bvid.is_empty() {
        return Err(ApiError::BadRequest("哔哩哔哩听书 bvid 为空".into()));
    }
    let resp = get_json("/x/web-interface/view", &[("bvid", bvid)]).await?;
    let d = get(&resp, "data").cloned().unwrap_or(Value::Null);
    let pages = get(&d, "pages").and_then(arr_of);
    // py remarks 数 pages 总条数（含无 cid 被跳过的分集）。
    let total_pages = pages.map(|p| p.len()).unwrap_or(0);
    let mut episodes = Vec::new();
    if let Some(pages) = pages {
        for p in pages {
            // py：cid 为 None 的分集跳过。
            let Some(cid_value) = get(p, "cid") else {
                continue;
            };
            if cid_value.is_null() {
                continue;
            }
            let cid = str_of(cid_value);
            if cid.is_empty() {
                continue;
            }
            let part = text_of(p, &["part"]);
            // py 缺省标题的序号是已生成的集数 + 1，不是页序号。
            let raw_title = if part.is_empty() {
                format!("第{}集", episodes.len() + 1)
            } else {
                part
            };
            let title = title_clean(&raw_title);
            let video_id = format!("{bvid}|{cid}");
            episodes.push(episode_json(&video_id, &title, bvid));
        }
    }
    let title = clean(&text_of(&d, &["title"]));
    // py detailContent 的 vod_pic 原样取 pic，不做 // 补全。
    let cover = text_of(&d, &["pic"]);
    let synopsis = clean(&text_of(&d, &["desc"]));
    let author = get(&d, "owner")
        .map(|owner| text_of(owner, &["name"]))
        .unwrap_or_default();
    let extra = json!({
        "author": author,
        "remarks": format!("{total_pages}集"),
    });
    Ok(json!({
        "id": bvid,
        "title": title,
        "cover": cover,
        "synopsis": synopsis,
        "extra": extra,
        "episodes": episodes,
    }))
}

pub(crate) async fn search(query: &str) -> ApiResult<Value> {
    // py searchContent 与 categoryContent 共用 _list；核心 search
    // 无页码参数，固定第 1 页。
    let items = list(query, 1).await?;
    Ok(json!({"items": items}))
}

/// 取流 id 解析：py `raw.split("|", 1)`，缺分隔或任一侧为空报错。
fn parse_play_id(raw: &str) -> ApiResult<(String, String)> {
    let raw = raw.trim();
    let Some((bvid, cid)) = raw.split_once('|') else {
        return Err(ApiError::BadRequest("哔哩哔哩听书该集没有播放地址".into()));
    };
    let bvid = bvid.trim();
    let cid = cid.trim();
    if bvid.is_empty() || cid.is_empty() {
        return Err(ApiError::BadRequest("哔哩哔哩听书该集没有播放地址".into()));
    }
    Ok((bvid.to_string(), cid.to_string()))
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
    // py：先 dash.audio[0] 的 baseUrl（或 base_url）。
    let mut url = String::new();
    if let Some(first) = get(&d, "dash")
        .and_then(|dash| get(dash, "audio"))
        .and_then(arr_of)
        .and_then(|audios| audios.first())
    {
        url = text_of(first, &["baseUrl", "base_url"]);
    }
    // 无则退 durl[0].url。
    if url.is_empty() {
        if let Some(first) = get(&d, "durl")
            .and_then(arr_of)
            .and_then(|durl| durl.first())
        {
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
    fn classes_six_keywords() {
        assert_eq!(CLASSES.len(), 6);
        assert_eq!(CLASSES[0], "有声小说");
        assert_eq!(CLASSES[1], "广播剧");
        assert_eq!(CLASSES[2], "评书");
        assert_eq!(CLASSES[3], "相声");
        assert_eq!(CLASSES[4], "英文有声书");
        assert_eq!(CLASSES[5], "同人音声");
    }

    #[test]
    fn clean_strips_tags_without_space() {
        // py _clean 用空串替换标签，标签两侧文字直接相连。
        assert_eq!(clean("<em class=\"keyword\">斗破</em>苍穹"), "斗破苍穹");
        assert_eq!(clean("  <b>白</b>眉大侠  "), "白眉大侠");
        assert_eq!(clean("纯文本"), "纯文本");
        assert_eq!(clean(""), "");
        // 没有配对 > 的 < 不是标签，正则不匹配，原样保留。
        assert_eq!(clean("a < b"), "a < b");
    }

    #[test]
    fn title_clean_replaces_hash_and_dollar() {
        assert_eq!(title_clean("第1集#上"), "第1集 上");
        assert_eq!(title_clean("结局$"), "结局");
        assert_eq!(title_clean(" <i>第2集</i>#下$ "), "第2集 下");
        assert_eq!(title_clean("第3集"), "第3集");
    }

    #[test]
    fn fix_pic_cases() {
        assert_eq!(
            fix_pic("//i0.hdslb.com/bfs/archive/x.jpg"),
            "https://i0.hdslb.com/bfs/archive/x.jpg"
        );
        assert_eq!(
            fix_pic("https://i0.hdslb.com/x.jpg"),
            "https://i0.hdslb.com/x.jpg"
        );
        assert_eq!(fix_pic(""), "");
    }

    #[test]
    fn row_to_item_fields() {
        let row = json!({
            "bvid": "BV1xx411c7mD",
            "title": "<em class=\"keyword\">斗破</em>苍穹 有声小说",
            "pic": "//i0.hdslb.com/bfs/archive/x.jpg",
            "duration": "12:34",
            "author": "某主播",
        });
        let item = row_to_item(&row).unwrap();
        assert_eq!(item["id"], "BV1xx411c7mD");
        assert_eq!(item["title"], "斗破苍穹 有声小说");
        assert_eq!(item["cover"], "https://i0.hdslb.com/bfs/archive/x.jpg");
        assert_eq!(item["remark"], "12:34");
    }

    #[test]
    fn row_to_item_skips_missing_bvid() {
        assert!(row_to_item(&json!({"title": "无 id"})).is_none());
        assert!(row_to_item(&json!({"bvid": ""})).is_none());
        // duration 是数字时按 py str() 口径转字符串。
        let item = row_to_item(&json!({"bvid": "BV1", "duration": 95})).unwrap();
        assert_eq!(item["remark"], "95");
    }

    #[test]
    fn play_id_split_once() {
        assert_eq!(
            parse_play_id("BV1xx411c7mD|123456").unwrap(),
            ("BV1xx411c7mD".to_string(), "123456".to_string())
        );
        assert_eq!(
            parse_play_id(" BV1 | 42 ").unwrap(),
            ("BV1".to_string(), "42".to_string())
        );
        assert!(parse_play_id("BV1xx411c7mD").is_err());
        assert!(parse_play_id("|123").is_err());
        assert!(parse_play_id("BV1|").is_err());
        assert!(parse_play_id("").is_err());
    }
}
