#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
BREW_PREFIX="$(brew --prefix)"
cd "$ROOT"
uv sync --locked
cmake -S . -B cmake-build-macos-release -G Ninja \
    -DCMAKE_BUILD_TYPE=Release -DBUILD_TESTS=ON -DBUILD_DOCS=OFF \
    -DSUNSHINE_LLVM_COVERAGE=ON -DBOOST_USE_STATIC=OFF \
    -DCMAKE_PREFIX_PATH="$BREW_PREFIX" \
    -DOPENSSL_ROOT_DIR="$(brew --prefix openssl@3)"
cmake --build cmake-build-macos-release --target sunshine test_sunshine --parallel "${JOBS:-4}"
LLVM_PROFILE_FILE="$ROOT/cmake-build-macos-release/custom-tests.profraw" \
    ./cmake-build-macos-release/tests/test_sunshine \
    --gtest_filter='Clipboard*:LowBandwidth*:CursorFocus*:*CursorFocus*:Viewport*:MonitorSwitch*'
test -f cmake-build-macos-release/Sunshine.app/Contents/Resources/assets/web/index.html
printf 'Built: %s\n' "$ROOT/cmake-build-macos-release/Sunshine.app"
