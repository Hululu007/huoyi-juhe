//! Live probe over the `/reading` family: the `/novel/player` gate answers
//! zero bytes for every shape, so the playback address has to come from a door
//! that still reaches the business layer.
//!
//! ```text
//! FQ_VID=<vid> FQ_SID=<sid> cargo test --manifest-path rust/Cargo.toml \
//!   --test live_reading_player -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;
use fqapi_core::sign::v5::{sign_playback_v5, sign_playback_v5_get, V5Identity};
use fqapi_core::upstream::http::HttpTransport;
use serde_json::{json, Value};
use std::io::Write;

const HOST_A: &str = "https://api5-normal-sinfonlinea.fqnovel.com";

fn gz(plain: &[u8]) -> Vec<u8> {
    let mut enc = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    enc.write_all(plain).unwrap();
    enc.finish().unwrap()
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_reading_player() {
    let dir = TempDir::new("reading-pool");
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
    let sid = std::env::var("FQ_SID").unwrap_or_default();
    let http = HttpTransport::new(15).expect("transport");
    let biz = json!({
        "detail_page_version": 0,
        "device_level": 1,
        "need_all_video_definition": true,
        "use_os_player": false,
        "video_platform": 1024,
    });
    let body = json!({
        "biz_param": biz,
        "mixed_video_id_map": {"1004": [vid.clone()]},
        "series_id": sid,
        "episode": 1,
        "dr_scene": "player",
    });

    let posts = [
        "/reading/bookapi/video_tab/multi_video_model/v1/",
        "/reading/bookapi/video_tab/multi_video_model/v1",
        "/reading/playlet/video_model/mget/v1/",
        "/reading/video_model/mget/v1/",
        "/novelfm/playerapi/video_model/mget/v1",
    ];
    for path in posts {
        let plain = serde_json::to_vec(&body).unwrap();
        let wire = gz(&plain);
        match sign_playback_v5(&format!("{HOST_A}{path}"), &wire, &identity) {
            Ok(s) => match http
                .request("POST", &s.url, &s.headers, Some(wire), None)
                .await
            {
                Ok(r) => println!(
                    "[POST {path}] status={} len={} {}",
                    r.status,
                    r.body.len(),
                    String::from_utf8_lossy(&r.body)
                        .chars()
                        .take(200)
                        .collect::<String>()
                ),
                Err(e) => println!("[POST {path}] transport {e:?}"),
            },
            Err(e) => println!("[POST {path}] sign {e}"),
        }
    }

    let gets: Vec<(&str, Vec<(&str, &str)>)> = vec![
        (
            "/reading/bookapi/video_tab/multi_video_model/v1/",
            vec![("video_id", vid.as_str()), ("content_type", "1004")],
        ),
        (
            "/reading/bookapi/video_tab/multi_video_model/v1/",
            vec![
                ("video_id", vid.as_str()),
                ("series_id", sid.as_str()),
                ("episode", "1"),
                ("need_all_video_definition", "1"),
            ],
        ),
        (
            "/reading/bookapi/video_tab/multi_video_model/v1/",
            vec![("mixed_video_id_map", "{\"1004\":[7699479064481893401]}")],
        ),
    ];
    for (path, extra) in gets {
        match sign_playback_v5_get(&format!("{HOST_A}{path}"), &extra, &identity) {
            Ok(s) => match http.request("GET", &s.url, &s.headers, None, None).await {
                Ok(r) => println!(
                    "[GET {path} {:?}] status={} len={} {}",
                    extra.iter().map(|(k, _)| *k).collect::<Vec<_>>(),
                    r.status,
                    r.body.len(),
                    String::from_utf8_lossy(&r.body)
                        .chars()
                        .take(200)
                        .collect::<String>()
                ),
                Err(e) => println!("[GET {path}] transport {e:?}"),
            },
            Err(e) => println!("[GET {path}] sign {e}"),
        }
    }
    let _ = Value::Null;
}
