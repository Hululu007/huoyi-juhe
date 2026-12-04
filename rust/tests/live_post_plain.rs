//! Live POST probe: the player door answers 0 bytes with the gzip envelope;
//! this tries plain-body shapes and body/header combinations to find one the
//! gate accepts.
//!
//! ```text
//! FQ_VID=<vid> FQ_SID=<sid> cargo test --manifest-path rust/Cargo.toml \
//!   --test live_post_plain -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;
use fqapi_core::sign::v5::{sign_playback_v5, V5Identity};
use fqapi_core::upstream::http::HttpTransport;
use serde_json::{json, Value};
use std::io::Write;

const HOST_A: &str = "https://api5-normal-sinfonlinea.fqnovel.com";
const PLAYER: &str = "/novel/player/multi_video_model/player/v1";

fn gz(plain: &[u8]) -> Vec<u8> {
    let mut encoder = flate2::write::GzEncoder::new(Vec::new(), flate2::Compression::default());
    encoder.write_all(plain).unwrap();
    encoder.finish().unwrap()
}

// 测试辅助函数：8 个参数是逐项喂给签名/传输层的用例旋钮，拆结构体
// 反而更绕；底树存量 clippy too_many_arguments，定点放行。
#[allow(clippy::too_many_arguments)]
async fn send(
    http: &HttpTransport,
    identity: &V5Identity<'_>,
    tag: &str,
    plain_body: Option<&Value>,
    gzip_body: bool,
    strip_encoding: bool,
    method: &str,
    path: &str,
) {
    let plain = plain_body.map(|v| serde_json::to_vec(v).unwrap());
    let wire = match (&plain, gzip_body) {
        (Some(p), true) => gz(p),
        (Some(p), false) => p.clone(),
        (None, _) => Vec::new(),
    };
    let sign_body: &[u8] = if wire.is_empty() { &[] } else { &wire };
    let base = format!("{HOST_A}{path}");
    let signed = match sign_playback_v5(&base, sign_body, identity) {
        Ok(s) => s,
        Err(error) => {
            println!("[{tag}] sign {error}");
            return;
        }
    };
    let mut headers = signed.headers;
    if strip_encoding {
        headers.retain(|(k, _)| !k.eq_ignore_ascii_case("Content-Encoding"));
    }
    let body = if wire.is_empty() { None } else { Some(wire) };
    match http
        .request(method, &signed.url, &headers, body, None)
        .await
    {
        Ok(resp) => {
            let text = String::from_utf8_lossy(&resp.body).to_string();
            let head: String = text.chars().take(300).collect();
            println!(
                "[{tag}] status={} len={} {head}",
                resp.status,
                resp.body.len()
            );
            if resp.body.len() > 120 {
                std::fs::write(format!("/tmp/fq_post_{tag}.json"), &resp.body).ok();
            }
        }
        Err(error) => println!("[{tag}] transport {error:?}"),
    }
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_post_plain() {
    let dir = TempDir::new("post-pool");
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

    let biz = json!({
        "detail_page_version": 0,
        "device_level": 1,
        "disable_digg_stat": false,
        "disable_video_relate_book": false,
        "need_all_video_definition": true,
        "need_mp4_align": false,
        "use_os_player": false,
        "use_server_dns": false,
        "video_platform": 1024,
    });

    let shapes = [
        (
            "mixed-gzip",
            json!({"biz_param": biz, "mixed_video_id_map": {"1004": [vid]}, "dr_scene": "player"}),
            true,
            false,
        ),
        (
            "mixed-plain",
            json!({"biz_param": biz, "mixed_video_id_map": {"1004": [vid]}, "dr_scene": "player"}),
            false,
            true,
        ),
        (
            "single-video_id",
            json!({"biz_param": biz, "video_id": vid, "dr_scene": "player"}),
            false,
            true,
        ),
        (
            "series-episode",
            json!({"biz_param": biz, "series_id": sid, "episode": 1, "dr_scene": "player"}),
            false,
            true,
        ),
        (
            "mixed+series",
            json!({"biz_param": biz, "series_id": sid, "episode": 1, "mixed_video_id_map": {"1004": [vid]}, "dr_scene": "player"}),
            false,
            true,
        ),
        ("bare-video", json!({"video_id": vid}), false, true),
    ];

    for (tag, body, gzip, strip) in shapes {
        send(
            &http,
            &identity,
            tag,
            Some(&body),
            gzip,
            strip,
            "POST",
            PLAYER,
        )
        .await;
    }
    // sanity: same door as GET with the extra query
    send(
        &http,
        &identity,
        "get-noBody",
        None,
        false,
        true,
        "GET",
        PLAYER,
    )
    .await;
}
