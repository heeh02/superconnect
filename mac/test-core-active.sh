#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Package.swift consumes SC_MAC_CORE_FFI_LIBRARY_PATH or its existing archive default.
# Keep Rust construction separate so native tests can use the verified server-built input.
exec "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test --package-path "$ROOT/mac" "$@"
