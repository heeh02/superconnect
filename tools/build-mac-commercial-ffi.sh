#!/bin/zsh
# Toolchain authority: release/TOOLCHAINS.lock.json and rust-toolchain.toml
set -euo pipefail

ROOT="${0:A:h:h}"
mode="${1:---host}"
case "$mode" in
  --host)
    case "$(uname -m)" in
      arm64) target="aarch64-apple-darwin" ;;
      x86_64) target="x86_64-apple-darwin" ;;
      *) print -u2 -- "mac_commercial_ffi:unsupported-host"; exit 1 ;;
    esac
    "$ROOT/tools/build-commercial-ffi.sh" --target "$target"
    ;;
  --universal)
    arm="$($ROOT/tools/build-commercial-ffi.sh --target aarch64-apple-darwin)"
    intel="$($ROOT/tools/build-commercial-ffi.sh --target x86_64-apple-darwin)"
    destination="$ROOT/.build/commercial-ffi/apple-universal/ffi-release"
    mkdir -p "$destination"
    /usr/bin/lipo -create \
      "$arm/libsuperconnect_commercial.a" \
      "$intel/libsuperconnect_commercial.a" \
      -output "$destination/libsuperconnect_commercial.a"
    print -r -- "$destination"
    ;;
  *)
    print -u2 -- "usage: build-mac-commercial-ffi.sh [--host|--universal]"
    exit 64
    ;;
esac
