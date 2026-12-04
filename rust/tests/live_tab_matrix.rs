//! Live matrix probe for the GET playback doors: same signature, different
//! query shapes, so a `PARAM_INVALID` can be turned into the field it wants.
//!
//! ```text
//! FQ_VID=<vid> FQ_SID=<sid> cargo test --manifest-path rust/Cargo.toml \
//!   --test live_tab_matrix -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;
use fqapi_core::sign::v5::{sign_playback_v5_get, V5Identity};
use fqapi_core::upstream::http::HttpTransport;

const HOSTS: [&str; 3] = [
    "https://api5-normal-sinfonlinea.fqnovel.com",
    "https://api5-normal-sinfonlineb.fqnovel.com",
    "https://api5-normal-sinfonlinec.fqnovel.com",
];

const PATHS: [&str; 5] = [
    "/reading/bookapi/video_tab/multi_video_model/v1/",
    "/reading/bookapi/video_tab/video_model/v",
    "/reading/bookapi/video_tab/video_detail/v",
    "/reading/bookapi/video_tab/multi_video_detail/v",
    "/reading/playlet/shortbuy_api/get_feed/v1/",
];

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_tab_matrix() {
    let dir = TempDir::new("matrix-pool");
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
    println!("[cfg] vid={vid} sid={sid}");
    let http = HttpTransport::new(15).expect("transport");

    let shapes: Vec<(&str, Vec<(&str, &str)>)> = vec![
        ("video_id", vec![("video_id", vid.as_str())]),
        ("vid", vec![("vid", vid.as_str())]),
        (
            "video_id+type",
            vec![("video_id", vid.as_str()), ("content_type", "1004")],
        ),
        (
            "video_id+platform",
            vec![("video_id", vid.as_str()), ("video_platform", "1024")],
        ),
        (
            "series+ep",
            vec![("series_id", sid.as_str()), ("episode", "1")],
        ),
        (
            "series+video",
            vec![("series_id", sid.as_str()), ("video_id", vid.as_str())],
        ),
        (
            "video_id+item_type",
            vec![("video_id", vid.as_str()), ("item_type", "1")],
        ),
        (
            "multi",
            vec![
                ("video_id", vid.as_str()),
                ("item_ids", vid.as_str()),
                ("need_all_video_definition", "1"),
            ],
        ),
    ];

    for host in HOSTS {
        for path in PATHS {
            let base = format!("{host}{path}");
            for (tag, extra) in &shapes {
                match sign_playback_v5_get(&base, extra, &identity) {
                    Ok(signed) => {
                        match http
                            .request("GET", &signed.url, &signed.headers, None, None)
                            .await
                        {
                            Ok(resp) => {
                                let text = String::from_utf8_lossy(&resp.body).to_string();
                                let head: String = text.chars().take(180).collect();
                                println!(
                                    "[{} {} {tag}] status={} len={} {head}",
                                    host.rsplit('.').nth(2).unwrap_or("?"),
                                    path.rsplit('/').nth(1).unwrap_or("?"),
                                    resp.status,
                                    resp.body.len()
                                );
                                if resp.body.len() > 200 {
                                    let name = format!(
                                        "/tmp/fq_matrix_{}_{}_{}.json",
                                        path.trim_matches('/').replace('/', "_"),
                                        tag,
                                        host.rsplit('.').nth(2).unwrap_or("h")
                                    );
                                    std::fs::write(name, &resp.body).ok();
                                }
                            }
                            Err(error) => println!("[{path} {tag}] transport {error:?}"),
                        }
                    }
                    Err(error) => println!("[{path} {tag}] sign {error}"),
                }
            }
        }
    }
}
