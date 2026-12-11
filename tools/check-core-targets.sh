#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$ROOT"
MANIFEST="$ROOT/core/Cargo.toml"
BUILD_SCRIPT="${SC_CORE_BUILD_SCRIPT:-$ROOT/tools/build-core-ffi.sh}"
TARGETS=(
  aarch64-apple-darwin
  x86_64-apple-darwin
  aarch64-apple-ios
  aarch64-apple-ios-sim
  x86_64-apple-ios
  aarch64-linux-android
  aarch64-unknown-linux-ohos
  x86_64-pc-windows-msvc
  aarch64-pc-windows-msvc
  x86_64-unknown-linux-gnu
)

usage() {
  printf '%s\n' \
    "usage: check-core-targets.sh (--host-only|--release-all|--target <triple>) [--profile <dev-ffi|ffi-release>]" >&2
  exit 64
}

mode=""
requested_target=""
profile="ffi-release"
while (( $# > 0 )); do
  case "$1" in
    --host-only|--release-all)
      [[ -z "$mode" ]] || usage
      mode="$1"
      shift
      ;;
    --target)
      [[ -z "$mode" && $# -ge 2 ]] || usage
      mode="--target"
      requested_target="$2"
      shift 2
      ;;
    --profile)
      (( $# >= 2 )) || usage
      profile="$2"
      shift 2
      ;;
    *) usage ;;
  esac
done
[[ -n "$mode" ]] || usage
case "$profile" in
  dev-ffi|ffi-release) ;;
  *)
    printf 'core_ffi_invalid_profile: %s\n' "$profile" >&2
    exit 65
    ;;
esac

target_is_declared() {
  local candidate="$1"
  local declared
  for declared in "${TARGETS[@]}"; do
    [[ "$candidate" == "$declared" ]] && return 0
  done
  return 1
}

rustup_bin="${SC_CORE_RUSTUP_BIN:-$(command -v rustup 2>/dev/null || true)}"
[[ -n "$rustup_bin" && -x "$rustup_bin" ]] || {
  printf '%s\n' "core_targets_missing_pinned_rustup" >&2
  exit 1
}
rustc_bin="$($rustup_bin which --toolchain "$SC_RUST_TOOLCHAIN_VERSION" rustc)"
rustdoc_bin="$($rustup_bin which --toolchain "$SC_RUST_TOOLCHAIN_VERSION" rustdoc)"
cargo_bin="$($rustup_bin which --toolchain "$SC_RUST_TOOLCHAIN_VERSION" cargo)"
[[ "$($cargo_bin --version)" == cargo\ "$SC_RUST_TOOLCHAIN_VERSION"\ * &&
   "$($rustc_bin --version)" == rustc\ "$SC_RUST_TOOLCHAIN_VERSION"\ * &&
   "$($rustdoc_bin --version)" == rustdoc\ "$SC_RUST_TOOLCHAIN_VERSION"\ * ]] || {
  printf '%s\n' "core_targets_toolchain_version_mismatch" >&2
  exit 1
}

cargo_command=(env "RUSTC=$rustc_bin" "RUSTDOC=$rustdoc_bin" "$cargo_bin")
tree_output="$("${cargo_command[@]}" tree \
  --locked --manifest-path "$MANIFEST" --edges normal,build --prefix none)"
while IFS= read -r dependency_line; do
  dependency_name="${dependency_line%% *}"
  case "$dependency_name" in
    tokio|async-std|async_std|smol|mio|socket2|quinn|s2n-quic|webrtc|laminar|getrandom|\
    winit|egui|eframe|iced|gtk|slint|cocoa|appkit|\
    keyring|security-framework|secret-service|windows-credentials|\
    windows|windows-core|windows-sys|windows-targets|objc|objc2|core-foundation|\
    jni|ndk|android-activity|ohos-*)
      printf 'core_dependency_denied: %s\n' "$dependency_name" >&2
      exit 1
      ;;
  esac
done <<< "$tree_output"
printf '%s\n' "ok: core dependency tree contains no denied platform/runtime capability"

host_target="$($rustc_bin -vV | sed -n 's/^host: //p')"
[[ -n "$host_target" ]] || {
  printf '%s\n' "core_targets_host_unknown" >&2
  exit 1
}

if [[ -n "$rustup_bin" ]]; then
  installed_targets="$($rustup_bin target list --installed)"
else
  installed_targets="$host_target"
fi

target_is_installed() {
  local candidate="$1"
  printf '%s\n' "$installed_targets" | grep -Fxq "$candidate"
}

build_target() {
  local candidate="$1"
  target_is_declared "$candidate" || {
    printf 'core_targets_unknown_target: %s\n' "$candidate" >&2
    return 1
  }
  target_is_installed "$candidate" || {
    printf 'core_targets_missing_toolchain: %s\n' "$candidate" >&2
    return 1
  }
  bash "$BUILD_SCRIPT" --target "$candidate" --profile "$profile"
  printf 'built: %s\n' "$candidate"
}

case "$mode" in
  --host-only)
    target_is_declared "$host_target" || {
      printf 'core_targets_unsupported_host: %s\n' "$host_target" >&2
      exit 1
    }
    build_target "$host_target"
    for target in "${TARGETS[@]}"; do
      [[ "$target" == "$host_target" ]] || printf 'not-provisioned: %s\n' "$target"
    done
    ;;
  --target)
    build_target "$requested_target"
    ;;
  --release-all)
    missing=0
    for target in "${TARGETS[@]}"; do
      if ! target_is_installed "$target"; then
        printf 'core_targets_missing_toolchain: %s\n' "$target" >&2
        missing=1
      fi
    done
    if (( missing )); then
      printf '%s\n' "core_targets_release_all_incomplete" >&2
      exit 1
    fi
    for target in "${TARGETS[@]}"; do
      build_target "$target"
    done
    ;;
esac
