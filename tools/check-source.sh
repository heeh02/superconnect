#!/usr/bin/env bash
# Public source checks run locally with no operator profile or production service.
set -euo pipefail
cd "$(dirname "$0")/.."
case "$#:${1:-}" in
  0:) media=0 ;;
  1:--linux-media) media=1 ;;
  *) echo "usage: bash tools/check-source.sh [--linux-media]" >&2; exit 64 ;;
esac
export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$PWD/.build/public-source}"
for manifest in core/Cargo.toml transport/Cargo.toml commercial/rust/Cargo.toml services/licensing/Cargo.toml; do
  cargo test --locked --all-features --manifest-path "$manifest"
done
bash transport/tests/abi-smoke.sh
python3 tools/test_inventory.py verify --root . --baselines qa/baselines/test-inventory
if (( media )); then
  cargo test --locked --manifest-path linux/Cargo.toml
  cargo build --release --locked --manifest-path linux/Cargo.toml --bin superconnect-linux-dev --examples
  display=(xvfb-run -a -s "-screen 0 1280x800x24 -nolisten tcp")
  "${display[@]}" "$CARGO_TARGET_DIR/release/examples/native_smoke" --present-stress
  "${display[@]}" "$CARGO_TARGET_DIR/release/examples/runtime_smoke"
fi
