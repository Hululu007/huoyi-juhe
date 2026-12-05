#!/usr/bin/env bash
# 把 prebuilt/core 里已发布的产物铺进 jniLibs。
#
# 平时不用跑：正常出包走 scripts/build_rust_backend.sh 现场编。
# 这台机器没有 Rust 工具链、又只改了 Dart 想立刻出包时，跑这个就行：
#
#   ./scripts/stage_core.sh            # 用 prebuilt/core 里最新的一版
#   ./scripts/stage_core.sh 2026.12.20 # 指定版本
#
# 铺完记得跑一次 flutter build，Gradle 会从 jniLibs 打包。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CORE_DIR="$ROOT/prebuilt/core"
JNI_DIR="$ROOT/android/app/src/main/jniLibs"

VERSION="${1:-}"
if [ -z "$VERSION" ]; then
  VERSION="$(
    ls "$CORE_DIR" 2>/dev/null \
      | sed -n 's/^fqapi_core-\(.*\)-android-arm64\.so$/\1/p' \
      | sort -V \
      | tail -1
  )"
fi
if [ -z "$VERSION" ]; then
  echo "错误：prebuilt/core 里没有产物" >&2
  exit 1
fi

echo "==> 用 v$VERSION 铺 jniLibs"
stage() {
  local arch="$1" abi="$2"
  local src="$CORE_DIR/fqapi_core-$VERSION-android-$arch.so"
  if [ ! -f "$src" ]; then
    echo "    跳过 $arch（没有这个包）"
    return
  fi
  mkdir -p "$JNI_DIR/$abi"
  cp "$src" "$JNI_DIR/$abi/libfqapi_core.so"
  echo "    $abi/libfqapi_core.so  ($(du -h "$src" | cut -f1))"
}

stage arm64 arm64-v8a
stage armv7 armeabi-v7a
stage x86_64 x86_64

echo "完成。"
