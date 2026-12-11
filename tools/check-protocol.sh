#!/bin/zsh
# Cross-language wire-protocol conformance harness; byte authority lives in proto/.
#
# Canonical Rust and active platform adapters must match proto/vectors.json byte-identically.
#
#   tools/check-protocol.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$ROOT"
fail=0

if find "$ROOT/shared/cpp" -type f \( -name '*.c' -o -name '*.cc' -o -name '*.cpp' -o -name '*.h' -o -name '*.hpp' \) 2>/dev/null | grep -q .; then
  echo "✗ retired shared C++ codec source is present"; exit 1
fi

echo "── Swift (mac/Tests) ──"
"$ROOT/mac/test-core-active.sh" --disable-sandbox \
  --filter 'Codec|VideoFrameMeta' \
  || { echo "  ✗ Swift conformance failed"; fail=1; }

echo "── Rust (Windows portable core) ──"
( cd "$ROOT" && "$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
    --manifest-path core/Cargo.toml repository_protocol_vectors_are_byte_exact ) \
  || { echo "  ✗ Rust conformance failed"; fail=1; }

echo "── Capability intent transaction v2 (Mac, Harmony, Android and Windows active) ──"
"$ROOT/tools/check-capability-intent-v2-wire.sh" \
  || { echo "  ✗ capability intent v2 wire conformance failed"; fail=1; }

echo "── Capability intent profile v2 (Mac, Harmony, Android and Windows active) ──"
"$ROOT/tools/check-capability-intent-profile-v2-wire.sh" \
  || { echo "  ✗ capability intent profile v2 wire conformance failed"; fail=1; }

echo "── UDP video (Core, Mac and Harmony active adapters) ──"
"$ROOT/tools/check-protocol-private.sh" \
  || { echo "  ✗ UDP video adapter conformance failed"; fail=1; }

echo
if [ "$fail" -eq 0 ]; then
  echo "✓ all protocol suites conform to their shared vectors"
else
  echo "✗ protocol conformance FAILED — see above"; exit 1
fi
