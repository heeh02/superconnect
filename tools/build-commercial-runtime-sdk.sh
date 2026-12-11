#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json and rust-toolchain.toml.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
exec python3 "$ROOT/tools/commercial_runtime_sdk.py" "$@"
