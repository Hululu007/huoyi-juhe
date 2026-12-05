//! Last round of playback-door probing: `/novel/player` answers zero bytes for
//! POST, so try the same family as GET (with and without query) and the
//! alternates that the core already knows (`video_model/v1`).
//!
//! ```text
//! FQ_VID=<vid> cargo test --manifest-path rust/Cargo.toml \
//!   --test live_door_retry -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;
use fqapi_core::sign::v5::{sign_playback_v5, sign_playback_v5_get, V5Identity};
use fqapi_core::upstream::http::HttpTransport;
use serde_json::json;
use std::io::Write;

const HOSTS: [&str; 4] = [
    "https://api5-normal-sinfonlinea.fqnovel.com",
    "https://api5-normal-lf.fqnovel.com",
    "https://api5-normal-sinfonlineb.fqnovel.com",
    "https://api-normal.fqnovel.com",
];

fn gz(plain: &[u8]) -> Vec<u8> {
    let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    enc.write_all(plain).unwrap();
    enc.finish().unwrap()
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_door_retry() {
    let dir = TempDir::new("retry-pool");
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
    let vid = std::env::var("FQ_VID").unwrap_or_default();
    let http = HttpTransport::new(15).expect("transport");

    let gets: Vec<(&str, Vec<(&str, &str)>)> = vec![
        (
            "/novel/player/video_model/v1/",
            vec![
                ("video_id", vid.as_str()),
                ("need_all_video_definition", "1"),
                ("video_platform", "1024"),
            ],
        ),
        (
            "/novel/player/multi_video_model/player/v1/",
            vec![("video_id", vid.as_str())],
        ),
        (
            "/novel/player/multi_video_model/player/v1",
            vec![("video_id", vid.as_str())],
        ),
        (
            "/novelfm/playerapi/video_model/mget/v1",
            vec![("video_id", vid.as_str()), ("tone_id", "0")],
        ),
    ];
    for host in HOSTS {
        for (path, extra) in &gets {
            match sign_playback_v5_get(&format!("{host}{path}"), extra, &identity) {
                Ok(s) => match http.request("GET", &s.url, &s.headers, None, None).await {
                    Ok(r) => println!(
                        "[GET {host} {path}] status={} len={} {}",
                        r.status,
                        r.body.len(),
                        String::from_utf8_lossy(&r.body)
                            .chars()
                            .take(160)
                            .collect::<String>()
                    ),
                    Err(e) => println!("[GET {host} {path}] transport {e:?}"),
                },
                Err(e) => println!("[GET {host} {path}] sign {e}"),
            }
        }
    }

    // POST to the single-video door
    for host in HOSTS {
        let path = "/novel/player/video_model/v1/";
        let plain = serde_json::to_vec(&json!({
            "biz_param": {"need_all_video_definition": true, "video_platform": 1024},
            "video_id": vid,
            "dr_scene": "player",
        }))
        .unwrap();
        let wire = gz(&plain);
        match sign_playback_v5(&format!("{host}{path}"), &wire, &identity) {
            Ok(s) => match http
                .request("POST", &s.url, &s.headers, Some(wire), None)
                .await
            {
                Ok(r) => println!(
                    "[POST {host} {path}] status={} len={} {}",
                    r.status,
                    r.body.len(),
                    String::from_utf8_lossy(&r.body)
                        .chars()
                        .take(160)
                        .collect::<String>()
                ),
                Err(e) => println!("[POST {host} {path}] transport {e:?}"),
            },
            Err(e) => println!("[POST {host} {path}] sign {e}"),
        }
    }
}
