//! 取流门诊断（live）：每道门各打一次，看它到底答什么。
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test video_door_probe -- --ignored --nocapture
//! ```

mod common;

use common::{build_server, pool_json, TempDir};

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_probe_every_playback_door() {
    let vid = std::fs::read_to_string("/tmp/fanqie_vid.txt")
        .ok()
        .and_then(|text| text.lines().next().map(str::to_string))
        .unwrap_or_default();
    let vid = if vid.trim().is_empty() {
        "7701288600888937497".to_string()
    } else {
        vid.trim().to_string()
    };

    let dir = TempDir::new("video-door-probe");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;

    let started = std::time::Instant::now();
    let rows = fqapi_core::endpoints::video::probe_playback_doors(&srv.ctx, &vid).await;
    println!("[doors] video_id={vid} took {:?}", started.elapsed());
    for (tag, result, len, head) in rows {
        println!("[doors] {tag:>34} | {result} | len={len}");
        if !head.is_empty() {
            println!("[doors] {tag:>34} | head: {head}");
        }
    }
}
