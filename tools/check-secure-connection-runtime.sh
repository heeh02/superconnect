#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tools/check_secure_connection_contract.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tools/tests/test_secure_connection_contract.py"
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$ROOT/core/Cargo.toml" \
  --test secure_connection --test secure_connection_ffi --no-fail-fast
"$ROOT/tools/with-rust-toolchain.sh" cargo test --locked --no-default-features \
  --manifest-path "$ROOT/core/Cargo.toml" \
  --test secure_connection --test secure_connection_ffi --no-fail-fast

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) abi_target=aarch64-apple-darwin ;;
  Darwin:x86_64) abi_target=x86_64-apple-darwin ;;
  Linux:x86_64|Linux:amd64) abi_target=x86_64-unknown-linux-gnu ;;
  *) print -u2 -- "secure_connection_gate_unsupported_host"; exit 1 ;;
esac
PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tools/core_abi_manifest.py" symbols \
  --target "$abi_target" --output "$ROOT/qa/baselines/product-symbols/core-abi.txt" --check
PYTHONDONTWRITEBYTECODE=1 python3 "$ROOT/tools/core_abi_manifest.py" generate-set --check

print -- "ok: secure connection runtime reducer FFI ABI and negative tests pass in full and minimal variants"
