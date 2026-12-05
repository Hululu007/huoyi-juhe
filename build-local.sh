#!/usr/bin/env bash
# 本地构建辅助脚本。
# 工具链默认放在工程同级目录的 tools/ 下（jdk24、flutter、gradle-9.3.1、
# android-sdk、gradle-home）；放在别处就设 TOOLS 指过去：
#   TOOLS=/opt/buildkit ./build-local.sh <命令>
set -euo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLS="${TOOLS:-$(dirname "$ROOT")/tools}"

export JAVA_HOME="$TOOLS/jdk24"
export PATH="$TOOLS/flutter/bin:$TOOLS/gradle-9.3.1/bin:$HOME/.cargo/bin:$JAVA_HOME/bin:$PATH"
export ANDROID_HOME="$TOOLS/android-sdk"
export ANDROID_SDK_ROOT="$ANDROID_HOME"
export ANDROID_NDK_HOME="$ANDROID_HOME/ndk/28.2.13676358"
export ANDROID_NDK_ROOT="$ANDROID_NDK_HOME"
export GRADLE_USER_HOME="$TOOLS/gradle-home"
export PUB_CACHE="${PUB_CACHE:-$HOME/.pub-cache}"
# chaquopy 打包要宿主机 python 3.11（不在默认路径就自己 export 一个）
if [ -z "${CHAQUOPY_BUILD_PYTHON:-}" ]; then
  CHAQUOPY_BUILD_PYTHON="$(command -v python3.11 || true)"
fi
if [ -z "${CHAQUOPY_BUILD_PYTHON:-}" ]; then
  # 系统里没有 3.11 时退回 uv 装的那份（uv python install 3.11）。
  CHAQUOPY_BUILD_PYTHON="$(ls -d "$HOME/.local/share/uv/python"/cpython-3.11*/bin/python3.11 \
    2>/dev/null | head -1 || true)"
fi
export CHAQUOPY_BUILD_PYTHON

cd "$ROOT"
exec "$@"
