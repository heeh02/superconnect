#!/bin/zsh
# Build the canonical Rust core for physical iPadOS and Apple Silicon simulator targets.
set -euo pipefail

ROOT=${0:A:h:h}
TOOLCHAIN_LOCK="$ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'ipados_core_toolchain_lock_missing_or_unsafe'; exit 1
}
source "$ROOT/tools/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$ROOT"
RUSTUP=${SC_IPADOS_RUSTUP_BIN:-$(command -v rustup 2>/dev/null || true)}
TOOLCHAIN=$SC_RUST_TOOLCHAIN_VERSION
OUTPUT_ROOT=${SC_IPADOS_CORE_OUTPUT_ROOT:-$ROOT/.build/ipados-core-archives}
TARGETS=(aarch64-apple-ios aarch64-apple-ios-sim)

[[ -n "$RUSTUP" && -x "$RUSTUP" ]] || {
  print -u2 -- 'ipados_core_missing_rustup'; exit 1
}
[[ ! -L "$OUTPUT_ROOT" ]] || {
  print -u2 -- 'ipados_core_output_root_is_symlink'; exit 1
}
mkdir -p "$OUTPUT_ROOT"
OUTPUT_ROOT=${OUTPUT_ROOT:A}

installed="$($RUSTUP target list --toolchain "$TOOLCHAIN" --installed)" || {
  print -u2 -- "ipados_core_toolchain_unavailable:$TOOLCHAIN"; exit 1
}
for target in $TARGETS; do
  print -r -- "$installed" | grep -Fxq "$target" || {
    print -u2 -- "ipados_core_target_missing:$target"; exit 1
  }
done

COMMERCIAL_OUTPUT_ROOT=${SC_IPADOS_COMMERCIAL_OUTPUT_ROOT:-$ROOT/.build/ipados-commercial-archives}
for target in $TARGETS; do
  SC_COMMERCIAL_FFI_OUTPUT_ROOT="$COMMERCIAL_OUTPUT_ROOT" \
  SC_COMMERCIAL_CARGO_TARGET_DIR="$COMMERCIAL_OUTPUT_ROOT/cargo-target" \
    "$ROOT/tools/build-commercial-ffi.sh" --target "$target" >/dev/null
done

CARGO="$($RUSTUP which --toolchain "$TOOLCHAIN" cargo)"
RUSTC="$($RUSTUP which --toolchain "$TOOLCHAIN" rustc)"
RUSTDOC="$($RUSTUP which --toolchain "$TOOLCHAIN" rustdoc)"
for tool in "$CARGO" "$RUSTC" "$RUSTDOC"; do
  [[ -f "$tool" && -x "$tool" && ! -L "$tool" ]] || {
    print -u2 -- "ipados_core_tool_missing:$tool"; exit 1
  }
done

for target in $TARGETS; do
  PATH="${RUSTUP:A:h}:$PATH" \
  SC_CORE_FFI_OUTPUT_ROOT="$OUTPUT_ROOT" \
  SC_CORE_CARGO_TARGET_DIR="$OUTPUT_ROOT/cargo-target" \
    "$ROOT/tools/build-core-ffi.sh" \
      --target "$target" --profile ffi-release --variant full
done

DEVICE="$OUTPUT_ROOT/aarch64-apple-ios/ffi-release/libsuperconnect_core.a"
SIMULATOR="$OUTPUT_ROOT/aarch64-apple-ios-sim/ffi-release/libsuperconnect_core.a"
DEVICE_RECEIPT="$OUTPUT_ROOT/aarch64-apple-ios/ffi-release/core-ffi-receipt-v1.json"
SIMULATOR_RECEIPT="$OUTPUT_ROOT/aarch64-apple-ios-sim/ffi-release/core-ffi-receipt-v1.json"
COMMERCIAL_DEVICE="$COMMERCIAL_OUTPUT_ROOT/aarch64-apple-ios/ffi-release/libsuperconnect_commercial.a"
COMMERCIAL_SIMULATOR="$COMMERCIAL_OUTPUT_ROOT/aarch64-apple-ios-sim/ffi-release/libsuperconnect_commercial.a"
"$ROOT/tools/build-core-ffi.sh" --verify-archive "$DEVICE" \
  --target aarch64-apple-ios --profile ffi-release --variant full
"$ROOT/tools/build-core-ffi.sh" --verify-archive "$SIMULATOR" \
  --target aarch64-apple-ios-sim --profile ffi-release --variant full

print -r -- "ipados_core_device_archive=$DEVICE"
print -r -- "ipados_core_device_receipt=$DEVICE_RECEIPT"
print -r -- "ipados_core_simulator_archive=$SIMULATOR"
print -r -- "ipados_core_simulator_receipt=$SIMULATOR_RECEIPT"
print -r -- "ipados_commercial_device_archive=$COMMERCIAL_DEVICE"
print -r -- "ipados_commercial_simulator_archive=$COMMERCIAL_SIMULATOR"
