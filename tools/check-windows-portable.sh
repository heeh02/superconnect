#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BUILD="$ROOT/.build/platform-windows-portable"

cmake -S "$ROOT/windows" -B "$BUILD" -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=OFF
cmake --build "$BUILD" --parallel
ctest --test-dir "$BUILD" --output-on-failure
