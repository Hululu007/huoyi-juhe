//! 阅读区端到端探针：分类 → 目录 → 详情 → 取流，一路走到「真拿到正文 /
//! 图集 / 音频地址」为止，用来核「内置小说 / 漫画 / 听书源在阅读功能里
//! 能不能真读」。只打印结果，不做断言（站方改版时本测试不标红，人看输出
//! 定修法）。
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test reading_e2e_probe -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::{build_server, pool_json, TempDir};
use fqapi_core::endpoints::Params;

fn pairs(items: &[(&str, &str)]) -> Params {
    Params::from_pairs(
        items
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect(),
    )
}

/// （站 id，类型）。挑各类型里现网活着、且是主流用法的站。
const SITES: &[(&str, &str)] = &[
    ("69story", "novel"),
    ("buliang", "novel"),
    ("aabook", "novel"),
    ("h528", "novel"),
    ("55comics", "comic"),
    ("kmh001", "comic"),
    ("mhbl", "comic"),
    ("tingyou", "audio"),
    ("ximalaya", "audio"),
    ("shuyinfm", "audio"),
];

/// 取流结果摘要：协议 / 长度 / 首段。novel 看正文长度，pics 看图数，
/// audio 看是不是 http(s) 直链。
fn summarize(url: &str) -> String {
    if let Some(rest) = url.strip_prefix("novel://") {
        let content_len = serde_json::from_str::<serde_json::Value>(rest)
            .ok()
            .and_then(|v| v["content"].as_str().map(str::len))
            .unwrap_or(0);
        let head: String = serde_json::from_str::<serde_json::Value>(rest)
            .ok()
            .and_then(|v| v["content"].as_str().map(|s| s.chars().take(24).collect()))
            .unwrap_or_default();
        format!("novel 正文 {content_len} 字 head={head:?}")
    } else if let Some(rest) = url.strip_prefix("pics://") {
        let n = rest.split("&&").filter(|s| !s.trim().is_empty()).count();
        let first = rest
            .split("&&")
            .next()
            .unwrap_or("")
            .chars()
            .take(60)
            .collect::<String>();
        format!("pics {n} 张 first={first}")
    } else if url.starts_with("http") {
        format!("http {} 字 {}", url.len(), &url[..url.len().min(70)])
    } else {
        format!("其它协议 {} 字 {}", url.len(), &url[..url.len().min(70)])
    }
}

#[tokio::test]
#[ignore]
async fn live_probe_play_end_to_end() {
    let dir = TempDir::new("reading-e2e");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let cats = srv.handler("reading_categories").expect("route");
    let catalog = srv.handler("reading_catalog").expect("route");
    let detail = srv.handler("reading_detail").expect("route");
    let play = srv.handler("reading_play").expect("route");
    for (site_id, kind) in SITES {
        let t0 = std::time::Instant::now();
        let Ok(cat_value) = cats(&srv.ctx, &pairs(&[("site_id", site_id)])).await else {
            println!("{site_id} ({kind}): CATEGORIES ERR");
            continue;
        };
        let first_cat = cat_value["categories"]
            .as_array()
            .and_then(|a| a.first())
            .and_then(|c| c["id"].as_str())
            .unwrap_or("")
            .to_string();
        let Ok(cat_out) = catalog(
            &srv.ctx,
            &pairs(&[
                ("site_id", site_id),
                ("category_id", &first_cat),
                ("page", "1"),
            ]),
        )
        .await
        else {
            println!("{site_id} ({kind}): CATALOG ERR");
            continue;
        };
        let first_id = cat_out["items"]
            .as_array()
            .and_then(|a| a.first())
            .and_then(|i| i["id"].as_str())
            .unwrap_or("")
            .to_string();
        if first_id.is_empty() {
            println!("{site_id} ({kind}): 目录空，跳过");
            continue;
        }
        let Ok(det) = detail(&srv.ctx, &pairs(&[("site_id", site_id), ("id", &first_id)])).await
        else {
            println!("{site_id} ({kind}): DETAIL ERR");
            continue;
        };
        let eps = det["episodes"].as_array().cloned().unwrap_or_default();
        let Some(ep) = eps.first() else {
            println!("{site_id} ({kind}): 详情无集");
            continue;
        };
        let video_id = ep["video_id"].as_str().unwrap_or("");
        let ep_title = ep["title"].as_str().unwrap_or("");
        match play(
            &srv.ctx,
            &pairs(&[("site_id", site_id), ("episode_id", video_id)]),
        )
        .await
        {
            Ok(v) => {
                let url = v["url"].as_str().unwrap_or("");
                if url.is_empty() {
                    println!("{site_id} ({kind}): 取流空地址 ep={ep_title:?}");
                } else {
                    println!(
                        "{site_id} ({kind}): eps={} ep={ep_title:?} → {} [{:?}]",
                        eps.len(),
                        summarize(url),
                        t0.elapsed()
                    );
                }
            }
            Err(e) => println!("{site_id} ({kind}): PLAY ERR {e} [{:?}]", t0.elapsed()),
        }
    }
}
