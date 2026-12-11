#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/sc-clang-module-cache}"
export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/sc-swiftpm-module-cache}"
export SC_REQUIRE_VT_ROUNDTRIP=1

echo "[mac-loopback-product] source Session → strict private responder → receiver media"
echo "[mac-loopback-product] hard failure: connected but zero receiver media submit"
echo "[mac-loopback-product] native H.264 must decrypt, decode and reach render submission"
exec bash "$ROOT/mac/test-core-active.sh" \
    --disable-sandbox \
    --filter 'MacSourcePrivateReceiverLoopbackProductTests|MacSourcePrivateReceiverNativeSecureMediaTests'
