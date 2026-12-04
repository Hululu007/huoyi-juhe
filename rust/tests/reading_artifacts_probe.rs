//! 阅读区**产物**探针：不只看到「取流返回了地址」，而是真去把那地址拉下来，
//! 核「图片能不能出、音频能不能放」。用来定位「有的漫画不出图 / 听书获取不到」。
//!
//! 对每个漫画站：分类 → 目录 → 详情 → 取流 → 解析 pics:// → 真实拉头/中/尾
//! 三张图（带站方头 vs 裸请求各一次，看防盗链是不是元凶）。
//! 对每个听书站：分类 → 目录 → 详情 → 取流 → 真实拉 Range 0-64K 的音频。
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test reading_artifacts_probe -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use std::collections::BTreeMap;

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

const COMICS: &[&str] = &[
    "55comics",
    "csmanhua",
    "dongmanla",
    "ho5ho",
    "kmh001",
    "kuaikan",
    "kxmanhua",
    "mhbl",
    "modu18",
    "nnhanman",
    "tencent",
];

const AUDIOS: &[&str] = &[
    "tingyou",
    "hsvoice31",
    "hysxs",
    "ximalaya",
    "hongguo",
    "shuyinfm",
    "tingshuwang",
    "lrts",
    "bilibili",
    "yuntu",
    "bookan",
    "asmrmoon",
    "asmrhoney",
];

fn headers_of(value: &serde_json::Value) -> BTreeMap<String, String> {
    let mut out = BTreeMap::new();
    if let Some(obj) = value["header"].as_object() {
        for (k, v) in obj {
            if let Some(v) = v.as_str() {
                out.insert(k.clone(), v.to_string());
            }
        }
    }
    out
}

fn client() -> reqwest::Client {
    fqapi_core::egress_proxy::apply_to_builder(
        reqwest::Client::builder().timeout(std::time::Duration::from_secs(25)),
    )
    .build()
    .expect("client")
}

fn magic(bytes: &[u8]) -> &'static str {
    if bytes.starts_with(&[0xFF, 0xD8, 0xFF]) {
        "jpeg"
    } else if bytes.starts_with(b"\x89PNG") {
        "png"
    } else if bytes.len() > 12 && &bytes[0..4] == b"RIFF" && &bytes[8..12] == b"WEBP" {
        "webp"
    } else if bytes.starts_with(b"GIF8") {
        "gif"
    } else if bytes.starts_with(b"<") {
        "html?"
    } else if bytes.is_empty() {
        "empty"
    } else {
        "other"
    }
}

async fn probe_image(
    http: &reqwest::Client,
    url: &str,
    headers: &BTreeMap<String, String>,
    with_headers: bool,
) -> String {
    let mut req = http.get(url);
    if with_headers {
        for (k, v) in headers {
            req = req.header(k.as_str(), v.as_str());
        }
    }
    match req.send().await {
        Ok(resp) => {
            let status = resp.status().as_u16();
            let ct = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("-")
                .to_string();
            let bytes = resp.bytes().await.unwrap_or_default();
            format!(
                "{status} ct={} {}B {}",
                ct.split(';').next().unwrap_or(&ct),
                bytes.len(),
                magic(&bytes)
            )
        }
        Err(e) => format!("ERR {e}"),
    }
}

async fn probe_audio(
    http: &reqwest::Client,
    url: &str,
    headers: &BTreeMap<String, String>,
) -> String {
    let mut req = http
        .get(url)
        .header(reqwest::header::RANGE, "bytes=0-65535");
    for (k, v) in headers {
        req = req.header(k.as_str(), v.as_str());
    }
    match req.send().await {
        Ok(resp) => {
            let status = resp.status().as_u16();
            let ct = resp
                .headers()
                .get(reqwest::header::CONTENT_TYPE)
                .and_then(|v| v.to_str().ok())
                .unwrap_or("-")
                .to_string();
            let bytes = resp.bytes().await.unwrap_or_default();
            format!(
                "{status} ct={} {}B head={}",
                ct.split(';').next().unwrap_or(&ct),
                bytes.len(),
                magic(&bytes)
            )
        }
        Err(e) => format!("ERR {e}"),
    }
}

/// 一个站走到「详情里的第一集」，拿不到就给出停在哪儿的原因。
async fn reach_first_episode(
    srv: &std::sync::Arc<fqapi_core::endpoints::Server>,
    site: &str,
) -> Result<(String, String, usize), String> {
    let cats = srv.handler("reading_categories").expect("route");
    let catalog = srv.handler("reading_catalog").expect("route");
    let detail = srv.handler("reading_detail").expect("route");

    let cat_value = cats(&srv.ctx, &pairs(&[("site_id", site)]))
        .await
        .map_err(|e| format!("分类失败 {e}"))?;
    let categories: Vec<String> = cat_value["categories"]
        .as_array()
        .map(|a| {
            a.iter()
                .filter_map(|c| c["id"].as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();
    let mut first_id = String::new();
    let mut tried = 0;
    for cat in &categories {
        if tried >= 4 {
            break;
        }
        tried += 1;
        let Ok(out) = catalog(
            &srv.ctx,
            &pairs(&[("site_id", site), ("category_id", cat), ("page", "1")]),
        )
        .await
        else {
            continue;
        };
        if let Some(id) = out["items"]
            .as_array()
            .and_then(|a| a.first())
            .and_then(|i| i["id"].as_str())
        {
            first_id = id.to_string();
            break;
        }
    }
    if first_id.is_empty() {
        return Err(format!("目录空（{} 个分类都试了）", categories.len()));
    }
    let det = detail(&srv.ctx, &pairs(&[("site_id", site), ("id", &first_id)]))
        .await
        .map_err(|e| format!("详情失败 {e}"))?;
    let eps = det["episodes"].as_array().cloned().unwrap_or_default();
    let Some(ep) = eps.first() else {
        return Err("详情无集".into());
    };
    Ok((
        ep["video_id"].as_str().unwrap_or("").to_string(),
        ep["title"].as_str().unwrap_or("").to_string(),
        eps.len(),
    ))
}

#[tokio::test]
#[ignore]
async fn live_probe_comic_images() {
    let dir = TempDir::new("reading-artifacts-comic");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let detail = srv.handler("reading_detail").expect("route");
    let play = srv.handler("reading_play").expect("route");
    let http = client();

    println!("\n=== 漫画：每站随机 3 章，图真的能拉下来吗 ===");
    for site in COMICS {
        let (video_id, ep_title, eps) = match reach_first_episode(&srv, site).await {
            Ok(v) => v,
            Err(e) => {
                println!("{site}: 断在 {e}");
                continue;
            }
        };
        // 用第一集所在书的详情，取前 2 章 + 中间一章，专治「某几章不出图」。
        let series_id = video_id.split(':').nth(1).unwrap_or("").to_string();
        let mut picks: Vec<(String, String)> = vec![(video_id.clone(), ep_title.clone())];
        if let Ok(det) = detail(&srv.ctx, &pairs(&[("site_id", site), ("id", &series_id)])).await {
            let list = det["episodes"].as_array().cloned().unwrap_or_default();
            let mut add = |i: usize| {
                if let Some(ep) = list.get(i) {
                    let vid = ep["video_id"].as_str().unwrap_or("").to_string();
                    let title = ep["title"].as_str().unwrap_or("").to_string();
                    if !vid.is_empty() && !picks.iter().any(|(v, _)| *v == vid) {
                        picks.push((vid, title));
                    }
                }
            };
            add(1);
            add(list.len() / 2);
        }
        for (vid, title) in picks {
            let out = match play(&srv.ctx, &pairs(&[("site_id", site), ("episode_id", &vid)])).await
            {
                Ok(v) => v,
                Err(e) => {
                    println!("{site} [{title}] vid={vid}: 取流失败 {e}");
                    continue;
                }
            };
            let url = out["url"].as_str().unwrap_or("");
            if !url.starts_with("pics://") {
                println!(
                    "{site} [{title}]: 不是 pics:// → {}",
                    &url[..url.len().min(70)]
                );
                continue;
            }
            let pics: Vec<&str> = url["pics://".len()..]
                .split("&&")
                .filter(|s| !s.trim().is_empty())
                .collect();
            if pics.is_empty() {
                println!("{site} [{title}] vid={vid}: pics 0 张");
                continue;
            }
            let headers = headers_of(&out);
            let with = probe_image(&http, pics[0], &headers, true).await;
            let without = probe_image(&http, pics[0], &headers, false).await;
            println!(
                "{site} [{title}]: 图={} 头={:?} 首图带头[{with}] 裸[{without}]",
                pics.len(),
                headers.keys().collect::<Vec<_>>()
            );
        }
    }
}

#[tokio::test]
#[ignore]
async fn live_probe_audio_streams() {
    let dir = TempDir::new("reading-artifacts-audio");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let play = srv.handler("reading_play").expect("route");
    let http = client();

    println!("\n=== 听书：音频真的能拉下来吗 ===");
    for site in AUDIOS {
        let (video_id, ep_title, eps) = match reach_first_episode(&srv, site).await {
            Ok(v) => v,
            Err(e) => {
                println!("{site}: 断在 {e}");
                continue;
            }
        };
        let out = match play(
            &srv.ctx,
            &pairs(&[("site_id", site), ("episode_id", &video_id)]),
        )
        .await
        {
            Ok(v) => v,
            Err(e) => {
                println!("{site}: 取流失败 {e}");
                continue;
            }
        };
        let url = out["url"].as_str().unwrap_or("");
        if url.is_empty() {
            println!("{site}: 取流空地址 ep={ep_title:?}");
            continue;
        }
        if !url.starts_with("http") {
            println!("{site}: 非 http 地址 → {}", &url[..url.len().min(90)]);
            continue;
        }
        let headers = headers_of(&out);
        let direct = probe_audio(&http, url, &headers).await;
        let bare = probe_audio(&http, url, &BTreeMap::new()).await;
        println!(
            "{site}: eps={eps} ep={ep_title:?} 头={:?}\n    带头 {direct}\n    裸   {bare}\n    url={}",
            headers.keys().collect::<Vec<_>>(),
            &url[..url.len().min(110)]
        );
    }
}

/// 打印 reqwest 错误的完整 cause 链：只报 "error sending request" 是看不
/// 出断在 DNS / TLS / 连接哪一层的。
#[tokio::test]
#[ignore]
async fn live_probe_audio_error_chain() {
    let cases = [
        ("ximalaya", "https://vod.xmcdn.com/download/1.0.0/storages/7a32-audiopay/AD/62/GKwRIUEKVBsYABXYHALojnvr.m4a?buy_key=aed65595bbd6d943057c57973f8b5b93&sign=7e8afa17944590b5ccc1b3ab7fd70fc5&timestamp=1796269427418000&token=1145&duration=234"),
        ("yuntu", "https://qiniustorage.yuntuys.com/2019-03-05/audio/df35b06ef0b9400bbf12f8fc3ac5a49f.mp3"),
    ];
    for (name, url) in cases {
        let c = client();
        match c
            .get(url)
            .header(reqwest::header::RANGE, "bytes=0-65535")
            .send()
            .await
        {
            Ok(r) => println!(
                "{name}: OK {} {}",
                r.status(),
                r.headers()
                    .get("content-type")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("-")
            ),
            Err(e) => {
                let mut cur: Option<&(dyn std::error::Error + 'static)> = Some(&e);
                let mut depth = 0;
                while let Some(err) = cur {
                    println!("{name}: depth{depth} {err}");
                    cur = err.source();
                    depth += 1;
                }
            }
        }
    }
}

/// 单站章节页直抓：打印状态、长度、图片正则命中数，定位「取流说没图」。
#[tokio::test]
#[ignore]
async fn live_probe_chapter_page_raw() {
    let cases = [
        (
            "kxmanhua",
            "https://kxmanhua.com/manga/2537/detail/90628",
            "https://kxmanhua.com/",
            r#"<img[^>]*src="(https://img\.imh99\.top/webtoon/content/[^"]+)""#,
        ),
        (
            "dongmanla",
            "https://www.dongman.la/manhua/chapter/5667/1/",
            "https://www.dongman.la/",
            r#"<img[^>]*src="([^"]+)""#,
        ),
    ];
    let http = client();
    for (name, url, referer, pat) in cases {
        let resp = http
            .get(url)
            .header("User-Agent", "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36")
            .header("Referer", referer)
            .send()
            .await;
        match resp {
            Ok(r) => {
                let status = r.status().as_u16();
                let ct = r
                    .headers()
                    .get("content-type")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("-")
                    .to_string();
                let body = r.text().await.unwrap_or_default();
                let re = regex::Regex::new(pat).unwrap();
                let hits: Vec<String> = re
                    .captures_iter(&body)
                    .take(3)
                    .map(|c| c[1].to_string())
                    .collect();
                println!(
                    "{name}: {status} ct={ct} len={} 命中={}\n   {:?}",
                    body.chars().count(),
                    re.captures_iter(&body).count(),
                    hits
                );
                let head: String = body.chars().take(160).collect();
                println!("   head={head:?}");
            }
            Err(e) => println!("{name}: ERR {e}"),
        }
    }
}
