//! Live gate probe: send the player doors by hand and print the *status code*,
//! so a 403/500 is distinguishable from an empty 200.
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test live_gate_status -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;
use fqapi_core::sign::v5::{sign_playback_v5, sign_playback_v5_get, V5Identity};
use fqapi_core::upstream::http::HttpTransport;
use std::io::Write;

const HOST_A: &str = "https://api5-normal-sinfonlinea.fqnovel.com";
const HOST_B: &str = "https://api5-normal-sinfonlineb.fqnovel.com";
const HOST_C: &str = "https://api5-normal-sinfonlinec.fqnovel.com";

fn body_for(video_id: &str) -> Vec<u8> {
    let value = serde_json::json!({
        "biz_param": {
            "detail_page_version": 0,
            "device_level": 1,
            "disable_digg_stat": false,
            "disable_video_relate_book": false,
            "need_all_video_definition": true,
            "need_mp4_align": false,
            "use_os_player": false,
            "use_server_dns": false,
            "video_platform": 1024,
        },
        "mixed_video_id_map": { "1004": [video_id] },
        "dr_scene": "player",
    });
    let plain = serde_json::to_vec(&value).unwrap();
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder.write_all(&plain).unwrap();
    encoder.finish().unwrap()
}

async fn hit(
    http: &HttpTransport,
    tag: &str,
    method: &str,
    url: &str,
    headers: Vec<(String, String)>,
    body: Option<Vec<u8>>,
) {
    match http
        .request(
            method,
            url,
            &headers,
            body,
            Some(std::time::Duration::from_secs(15)),
        )
        .await
    {
        Ok(resp) => {
            let text = String::from_utf8_lossy(&resp.body).to_string();
            let head: String = text.chars().take(240).collect();
            let interesting: Vec<String> = resp
                .headers
                .iter()
                .filter(|(k, _)| {
                    let k = k.to_ascii_lowercase();
                    k.contains("tt-") || k == "server" || k == "content-length" || k == "x-via"
                })
                .map(|(k, v)| format!("{k}={v}"))
                .collect();
            println!(
                "[{tag}] status={} len={} [{}] body={head}",
                resp.status,
                resp.body.len(),
                interesting.join(" ")
            );
        }
        Err(error) => println!("[{tag}] transport error: {error:?}"),
    }
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_gate_status() {
    let dir = TempDir::new("live-gate-status");
    std::fs::create_dir_all(dir.join("config")).unwrap();
    let pool = DevicePool::new(dir.join("config/device_pool.json"))
        .await
        .expect("pool");
    pool.refill(1).await.expect("register");
    let dev = pool.get().await.expect("device");
    let cdid = if dev.cdid.is_empty() {
        dev.openudid.clone()
    } else {
        dev.cdid.clone()
    };
    let identity = V5Identity {
        device_id: &dev.device_id,
        install_id: &dev.install_id,
        cdid: &cdid,
    };
    println!(
        "[reg] device_id={} install_id={}",
        dev.device_id, dev.install_id
    );
    let http = HttpTransport::new(20).expect("transport");
    let vid = std::env::var("FQ_VID").unwrap_or_else(|_| "7701288600888937497".to_string());
    let body = body_for(&vid);
    println!("[body] gz len={}", body.len());

    let candidates = [
        (
            format!("{HOST_A}/novel/player/multi_video_model/player/v1"),
            "v5-a",
        ),
        (
            format!("{HOST_A}/novel/player/multi_video_model/player/v1/"),
            "v5-a-slash",
        ),
        (format!("{HOST_A}/novel/player/video_model/v1/"), "model-a"),
        (format!("{HOST_C}/novel/player/video_model/v1/"), "model-c"),
    ];
    for (url, tag) in candidates {
        match sign_playback_v5(&url, &body, &identity) {
            Ok(signed) => {
                hit(
                    &http,
                    tag,
                    "POST",
                    &signed.url,
                    signed.headers,
                    Some(body.clone()),
                )
                .await
            }
            Err(error) => println!("[{tag}] sign error: {error}"),
        }
    }

    let tab = format!("{HOST_B}/reading/bookapi/video_tab/multi_video_model/v1/");
    match sign_playback_v5_get(&tab, &[("video_id", vid.as_str())], &identity) {
        Ok(signed) => hit(&http, "tab-b", "GET", &signed.url, signed.headers, None).await,
        Err(error) => println!("[tab-b] sign error: {error}"),
    }
}
