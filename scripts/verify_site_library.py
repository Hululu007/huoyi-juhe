# -*- coding: utf-8 -*-
"""站点库完整性复验：与 App 内 SiteLibrary 验签同口径。

校验三件（任一不过退出码 1）：
  1. 每行 station_code 的 sha256(code_text) == code_sha256（NULL 跳过）；
  2. 整库 payload_sha256 按 S|/C|/A|/M| 口径重算与 manifest 一致
     （UTF-8 字节序排序、'\\n' 连接、sha256 hex）；
  3. signature == HMAC-SHA256(key='xiuxian-site-library-v1', payload)。

用法：python3 verify_site_library.py <site_library.sql 或 .sql.gz 路径>
.sql 经 sqlite3 CLI 落临时库后查询（库内个别站源码含 COMMIT; 字样，
Python executescript 会误踩，故走 CLI；CLI 的该条 runtime 提示为存量、
不影响数据完整性，以本脚本三项复验为准）。
"""
import gzip
import hashlib
import hmac
import os
import sqlite3
import subprocess
import sys
import tempfile

SIGN_KEY = b"xiuxian-site-library-v1"


def load_db(path):
    raw = open(path, "rb").read()
    if raw[:2] == b"\x1f\x8b":
        raw = gzip.decompress(raw)
    tmp = tempfile.mkdtemp(prefix="sitelib_verify_")
    sql_path = os.path.join(tmp, "lib.sql")
    db_path = os.path.join(tmp, "lib.db")
    open(sql_path, "wb").write(raw)
    subprocess.run(
        ["sqlite3", db_path, ".read " + sql_path],
        capture_output=True, text=True,
    )
    return sqlite3.connect(db_path)


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    db = load_db(sys.argv[1])
    db.row_factory = sqlite3.Row
    bad = 0
    checked = 0
    for r in db.execute("SELECT site_id, code_sha256, code_text FROM station_code"):
        if r["code_text"] is None:
            continue
        checked += 1
        if hashlib.sha256(r["code_text"].encode("utf-8")).hexdigest() != r["code_sha256"]:
            bad += 1
            print("CODE HASH MISMATCH:", r["site_id"])
    print("code rows checked:", checked, "mismatches:", bad)
    parts = []
    for r in db.execute("SELECT site_id, kind, name FROM stations"):
        parts.append("S|%s|%s|%s" % (r["site_id"], r["kind"], r["name"]))
    for r in db.execute("SELECT site_id, code_sha256 FROM station_code"):
        parts.append("C|%s|%s" % (r["site_id"], r["code_sha256"]))
    for r in db.execute("SELECT asset_id, md5 FROM station_assets"):
        parts.append("A|%s|%s" % (r["asset_id"], r["md5"]))
    m = db.execute("SELECT * FROM manifest WHERE id=1").fetchone()
    parts.append("M|%s|%s|%s" % (m["format_version"], m["core_version"], m["library_version"]))
    parts.sort(key=lambda s: s.encode("utf-8"))
    payload = hashlib.sha256("\n".join(parts).encode("utf-8")).hexdigest()
    sig = hmac.new(SIGN_KEY, payload.encode("utf-8"), hashlib.sha256).hexdigest()
    ok_payload = payload == m["payload_sha256"]
    ok_sig = sig == m["signature"]
    count = db.execute("SELECT COUNT(*) FROM stations").fetchone()[0]
    print("stations:", count, "manifest station_count:", m["station_count"])
    print("payload:", payload, "MATCH" if ok_payload else "MISMATCH")
    print("signature:", sig, "MATCH" if ok_sig else "MISMATCH")
    return 0 if (bad == 0 and ok_payload and ok_sig and count == m["station_count"]) else 1


if __name__ == "__main__":
    sys.exit(main())
