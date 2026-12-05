//! `main_url` 有两种形态，混淆它们会让 fallback 列表（含 1080p）整片解不出来。
//! 实例见 .agents/notes/implemented/bug-fix/2026-10-12-short-drama-1080p-variant-merge.md

use super::*;
use serde_json::json;

fn entry(main_url: String) -> Map<String, Value> {
    json!({
        "main_url": main_url,
        "spade_a": "orws8mOJLdlTlhnvZZQr32GULuhXkBvtUpAf7GWQKNtUohyPjw==",
    })
    .as_object()
    .unwrap()
    .clone()
}

#[test]
fn spade_encrypted_main_url_reaches_the_decryptor_intact() {
    // spade 密文：base64 解出来以 a8 00 01 00 开头。旧实现无条件先解一层
    // base64 再交给 decrypt_spade_url，密文被毁成不可再解的字节串——面板
    // 会拿到一个不是 URL 的垃圾串（实测就是 1080P 那一档）。
    let mut blob = vec![0xa8u8, 0x00, 0x01, 0x00];
    blob.extend(0u8..32);
    let main_url = base64::engine::general_purpose::STANDARD.encode(&blob);
    let seed = b"AAAA".to_vec();

    let (url, _) = decrypt_variant_entry(&entry(main_url.clone()), Some(&seed)).unwrap();
    assert_eq!(
        url,
        decrypt_spade_url(&main_url, &seed),
        "spade ciphertext must not be pre-decoded before decrypt_spade_url"
    );
}

#[test]
fn base64_wrapped_plain_url_still_decodes() {
    // 明文地址：base64 解出来直接以 http 开头，必须照旧解出来。
    let main_url =
        base64::engine::general_purpose::STANDARD.encode(b"https://example.test/1080.mp4");
    let (url, key) = decrypt_variant_entry(&entry(main_url), Some(b"AAAA")).unwrap();
    assert_eq!(url, "https://example.test/1080.mp4");
    assert_eq!(key.len(), 16);
}

fn b64(url: &str) -> String {
    base64::engine::general_purpose::STANDARD.encode(url.as_bytes())
}

fn entry_with(fields: &[(&str, String)]) -> Map<String, Value> {
    let mut map = serde_json::Map::new();
    for (k, v) in fields {
        map.insert(k.to_string(), json!(v));
    }
    map.insert(
        "spade_a".to_string(),
        json!("orws8mOJLdlTlhnvZZQr32GULuhXkBvtUpAf7GWQKNtUohyPjw=="),
    );
    map
}

// 备用地址（2026-12-01 播放诊断批）：主地址解得出时 backup_url 必须
// 活着交出来，否则主地址 CDN 对象缺失（404）的集在 App 里永远播不了。
#[test]
fn backup_url_survives_when_main_decodes() {
    let info = entry_with(&[
        ("main_url", b64("https://cdn-a.test/ep404-1080.mp4")),
        ("backup_url", b64("https://cdn-b.test/ep404-1080.mp4")),
    ]);
    let (url, _) = decrypt_variant_entry(&info, Some(b"AAAA")).unwrap();
    assert_eq!(url, "https://cdn-a.test/ep404-1080.mp4");
    assert_eq!(
        decrypt_variant_backup_url(&info, Some(b"AAAA")).as_deref(),
        Some("https://cdn-b.test/ep404-1080.mp4")
    );
}

#[test]
fn backup_url_absent_without_distinct_backup() {
    // 只有主地址：无备用。
    let info = entry_with(&[("main_url", b64("https://cdn-a.test/only.mp4"))]);
    assert_eq!(decrypt_variant_backup_url(&info, Some(b"AAAA")), None);
    // 备用与主地址相同：不算备用（换过去还是同一个死对象）。
    let info = entry_with(&[
        ("main_url", b64("https://cdn-a.test/same.mp4")),
        ("backup_url", b64("https://cdn-a.test/same.mp4")),
    ]);
    assert_eq!(decrypt_variant_backup_url(&info, Some(b"AAAA")), None);
}

#[test]
fn backup_url_falls_to_second_backup_field() {
    // 主地址走 backup_url 字段才解得出（main 是解不开的密文形态）时，
    // 备用应落到 backup_url_1，而不是把已选中的地址再报一遍。
    let info = entry_with(&[
        ("backup_url", b64("https://cdn-b.test/chosen.mp4")),
        ("backup_url_1", b64("https://cdn-c.test/second.mp4")),
    ]);
    let (url, _) = decrypt_variant_entry(&info, None).unwrap();
    assert_eq!(url, "https://cdn-b.test/chosen.mp4");
    assert_eq!(
        decrypt_variant_backup_url(&info, None).as_deref(),
        Some("https://cdn-c.test/second.mp4")
    );
}
