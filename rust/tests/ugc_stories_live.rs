//! 番茄 UGC 短故事真站冒烟（2026-12-03 接入验真）：信息流真出卡片、
//! 游标翻页、详情真出正文范围字段。
//!
//! 默认不跑（`#[ignore]`），只在联调时显式触发：
//!
//! ```text
//! cargo test --manifest-path rust/Cargo.toml --test ugc_stories_live -- --ignored --nocapture --test-threads=1
//! ```

mod common;

use std::time::Instant;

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

fn post_cells(value: &serde_json::Value) -> Vec<&serde_json::Value> {
    let mut out = Vec::new();
    if let Some(cells) = value
        .get("data")
        .and_then(|d| d.get("cell_view"))
        .and_then(|c| c.get("cell_data"))
        .and_then(|v| v.as_array())
    {
        for cell in cells {
            if let Some(post) = cell
                .get("mixed_data")
                .and_then(|m| m.get("post_data"))
                .filter(|p| p.is_object())
            {
                out.push(post);
            }
        }
    }
    out
}

#[tokio::test]
#[ignore = "hits the live fanqie upstream"]
async fn live_ugc_stories_feed_and_detail() {
    let dir = TempDir::new("ugc-stories");
    let srv = build_server(&dir, None, &[], &[], &pool_json(1)).await;
    let feed = srv.handler("ugc_stories").expect("route ugc_stories");

    let t = Instant::now();
    let page1 = feed(&srv.ctx, &pairs(&[("offset", "0")]))
        .await
        .expect("ugc_stories first page must succeed");
    let posts = post_cells(&page1);
    println!(
        "ugc feed page1 ok in {:?}: posts={}",
        t.elapsed(),
        posts.len()
    );
    assert!(!posts.is_empty(), "feed must return at least one post card");
    for post in posts.iter().take(5) {
        println!(
            "  post_id={} title={} book={} item={} author={}",
            post.get("post_id")
                .map(|v| v.to_string())
                .unwrap_or_default(),
            post.get("title").and_then(|v| v.as_str()).unwrap_or(""),
            post.get("relate_book_id")
                .map(|v| v.to_string())
                .unwrap_or_default(),
            post.get("relate_item_id")
                .map(|v| v.to_string())
                .unwrap_or_default(),
            post.get("user_info")
                .and_then(|u| u.get("user_name"))
                .and_then(|v| v.as_str())
                .unwrap_or(""),
        );
    }

    // 游标只认回包：has_more 时必须带 next_offset 与 session_id。
    let data = page1.get("data").expect("envelope data");
    let has_more = data
        .get("has_more")
        .and_then(|v| v.as_bool())
        .unwrap_or(false);
    let first_post_id = posts[0]
        .get("post_id")
        .map(|v| v.to_string().trim_matches('"').to_string())
        .unwrap_or_default();
    assert!(!first_post_id.is_empty(), "first post must carry post_id");

    if has_more {
        let next_offset = data
            .get("next_offset")
            .and_then(|v| v.as_i64())
            .expect("has_more page must carry next_offset");
        let session_id = data
            .get("session_id")
            .and_then(|v| v.as_str())
            .unwrap_or("");
        let offset_s = next_offset.to_string();
        let page2 = feed(
            &srv.ctx,
            &pairs(&[("offset", offset_s.as_str()), ("session_id", session_id)]),
        )
        .await
        .expect("ugc_stories second page must succeed");
        let posts2 = post_cells(&page2);
        println!("ugc feed page2 ok: posts={}", posts2.len());
        assert!(!posts2.is_empty(), "second page must return post cards");
        let second_first = posts2[0]
            .get("post_id")
            .map(|v| v.to_string())
            .unwrap_or_default();
        assert_ne!(
            posts[0]
                .get("post_id")
                .map(|v| v.to_string())
                .unwrap_or_default(),
            second_first,
            "second page must not repeat the first card"
        );
    }

    // 详情走现行 novel_detail（post_id）：真出正文范围字段。
    let detail = srv.handler("novel_detail").expect("route novel_detail");
    let t = Instant::now();
    let detail_value = detail(&srv.ctx, &pairs(&[("post_id", first_post_id.as_str())]))
        .await
        .expect("novel_detail for ugc post must succeed");
    let d = detail_value.get("data").expect("detail data");
    let html_len = d
        .get("html_content")
        .and_then(|v| v.as_str())
        .map(|s| s.chars().count())
        .unwrap_or(0);
    println!(
        "ugc detail ok in {:?}: post={} title={} html_chars={} status={} privacy={} truncate_flag={} truncate_word_num={}",
        t.elapsed(),
        d.get("post_id").map(|v| v.to_string()).unwrap_or_default(),
        d.get("title").and_then(|v| v.as_str()).unwrap_or(""),
        html_len,
        d.get("status").map(|v| v.to_string()).unwrap_or_default(),
        d.get("ugc_privacy").map(|v| v.to_string()).unwrap_or_default(),
        d.get("truncate_flag").map(|v| v.to_string()).unwrap_or_default(),
        d.get("truncate_word_num")
            .map(|v| v.to_string())
            .unwrap_or_default(),
    );
    assert!(
        html_len > 0 || d.get("truncate_word_num").is_some(),
        "detail must carry a body or explicit truncation info"
    );
}
