#!/bin/zsh
# Toolchain authority: release/TOOLCHAINS.lock.json and rust-toolchain.toml
set -euo pipefail

ROOT="${0:A:h:h}"
target=""
profile="ffi-release"
while (( $# > 0 )); do
  case "$1" in
    --target) target="${2:-}"; shift 2 ;;
    --profile) profile="${2:-}"; shift 2 ;;
    *) print -u2 -- "usage: build-commercial-ffi.sh --target <triple> [--profile <profile>]"; exit 64 ;;
  esac
done
[[ -n "$target" ]] || {
  print -u2 -- "commercial_ffi:target-required"
  exit 64
}
[[ "$profile" == "ffi-release" ]] || {
  print -u2 -- "commercial_ffi:unsupported-profile:$profile"
  exit 64
}

manifest="$ROOT/commercial/rust/Cargo.toml"
cargo_target="${SC_COMMERCIAL_CARGO_TARGET_DIR:-$ROOT/.build/commercial-ffi-cargo-target}"
output_root="${SC_COMMERCIAL_FFI_OUTPUT_ROOT:-$ROOT/.build/commercial-ffi}"
destination="$output_root/$target/$profile"
"$ROOT/tools/with-rust-toolchain.sh" rustup target add "$target" >/dev/null
CARGO_TARGET_DIR="$cargo_target" "$ROOT/tools/with-rust-toolchain.sh" cargo build --locked \
  --manifest-path "$manifest" --target "$target" --profile "$profile" >&2
archive="$cargo_target/$target/$profile/libsuperconnect_commercial.a"
[[ -f "$archive" ]] || {
  print -u2 -- "commercial_ffi:archive-missing:$target"
  exit 1
}
mkdir -p "$destination"
cp "$archive" "$destination/libsuperconnect_commercial.a"
print -r -- "$destination"
