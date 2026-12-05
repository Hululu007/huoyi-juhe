//! Live probe: does the device registrar still get a usable identity, and do
//! the playback doors answer a freshly registered device?
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test live_reg_door_probe -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use common::TempDir;
use fqapi_core::device::DevicePool;

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_register_then_probe_doors() {
    let dir = TempDir::new("live-reg-probe");
    let pool_path = dir.join("config/device_pool.json");
    std::fs::create_dir_all(dir.join("config")).unwrap();
    let pool = DevicePool::new(&pool_path).await.expect("pool");
    let started = std::time::Instant::now();
    match pool.refill(1).await {
        Ok(()) => println!("[reg] refill ok in {:?}", started.elapsed()),
        Err(error) => {
            println!("[reg] refill FAILED in {:?}: {error}", started.elapsed());
            return;
        }
    }
    let device = match pool.get().await {
        Ok(d) => d,
        Err(error) => {
            println!("[reg] get FAILED: {error}");
            return;
        }
    };
    println!(
        "[reg] device_id={} install_id={} cdid={} openudid={}",
        device.device_id, device.install_id, device.cdid, device.openudid
    );
    let raw = std::fs::read_to_string(&pool_path).unwrap_or_default();
    std::fs::write("/tmp/fq_live_pool.json", &raw).ok();
    println!("[reg] pool json len={}", raw.len());

    let dir2 = TempDir::new("live-reg-door");
    let srv = common::build_server(&dir2, None, &[], &[], &raw).await;
    let feed = srv.handler("homepage_recommend").expect("route");
    let params = fqapi_core::endpoints::Params::from_pairs(
        [("tab_type", "8"), ("tab_index", "2"), ("offset", "0")]
            .iter()
            .map(|(k, v)| (k.to_string(), v.to_string()))
            .collect(),
    );
    let started = std::time::Instant::now();
    match feed(&srv.ctx, &params).await {
        Ok(value) => {
            let text = serde_json::to_string(&value).unwrap_or_default();
            println!(
                "[home] ok in {:?} len={} video_data_occ={}",
                started.elapsed(),
                text.len(),
                text.matches("\"video_data\"").count()
            );
            std::fs::write("/tmp/fq_live_home.json", &text).ok();
        }
        Err(error) => println!("[home] ERR in {:?}: {error:?}", started.elapsed()),
    }

    // Now the doors, with whatever vid the home feed gave us.
    let vid = std::fs::read_to_string("/tmp/fq_live_vid.txt")
        .ok()
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .unwrap_or_else(|| "7701288600888937497".to_string());
    let rows = fqapi_core::endpoints::video::probe_playback_doors(&srv.ctx, &vid).await;
    for (tag, result, len, head) in rows {
        println!("[doors] {tag:>34} | {result} | len={len} | {head}");
    }
}
