#!/bin/zsh
# Standard UDP conformance: actual Swift and ArkTS/native Rust adapters must encode and reassemble
# proto/vectors-private.json byte-identically. The historical entry-point name is retained.
#   tools/check-protocol-private.sh
set -u
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
fail=0
native_addon=''
native_build_dir=''

cleanup_native_addon() {
  if [[ -n "$native_build_dir" && -d "$native_build_dir" ]]; then
    rm -rf "$native_build_dir"
  fi
}
trap cleanup_native_addon EXIT

prepare_native_addon() {
  if [[ -n "${SC_UDP_NATIVE_ADDON:-}" ]]; then
    if [[ -f "$SC_UDP_NATIVE_ADDON" ]]; then
      native_addon="$SC_UDP_NATIVE_ADDON"
      return 0
    fi
    echo "NOT_EXECUTED: SC_UDP_NATIVE_ADDON does not exist: $SC_UDP_NATIVE_ADDON"
    return 77
  fi

  local dev_eco_sdk="${SC_UDP_NATIVE_NAPI_SYSROOT:-/Applications/DevEco-Studio.app/Contents/sdk/default/openharmony/native/sysroot/usr/include}"
  local clangxx="${SC_UDP_NATIVE_CLANGXX:-$(command -v clang++ 2>/dev/null || true)}"
  local core_archive="${SC_UDP_NATIVE_CORE_ARCHIVE:-}"
  if [[ -z "$core_archive" ]]; then
    local core_library
    core_library="$("$ROOT/tools/build-mac-core-ffi.sh" --host)" || return $?
    core_archive="$core_library/libsuperconnect_core.a"
  fi
  if [[ -z "$clangxx" || ! -x "$clangxx" || ! -s "$core_archive" ]]; then
    echo "NOT_EXECUTED: native UDP addon needs clang++, DevEco NAPI headers, and an existing Core archive"
    echo "NOT_EXECUTED: clangxx=$clangxx core_archive=$core_archive napi_root=$dev_eco_sdk"
    return 77
  fi

  native_build_dir="$(mktemp -d "${TMPDIR:-/tmp}/sc-udp-native-addon.XXXXXX")" || return 77
  local staged="$native_build_dir/include"
  local output="${SC_UDP_NATIVE_ADDON_OUTPUT:-$native_build_dir/superconnect-udp-video.node}"
  mkdir -p "$staged/napi" "$staged/info" "${output:h}"
  for file in native_api.h common.h; do
    [[ -f "$dev_eco_sdk/napi/$file" ]] || {
      echo "NOT_EXECUTED: missing DevEco NAPI header $dev_eco_sdk/napi/$file"
      return 77
    }
    cp "$dev_eco_sdk/napi/$file" "$staged/napi/$file"
  done
  for file in node_api.h node_api_types.h js_native_api.h js_native_api_types.h; do
    [[ -f "$dev_eco_sdk/$file" ]] || {
      echo "NOT_EXECUTED: missing DevEco NAPI header $dev_eco_sdk/$file"
      return 77
    }
    cp "$dev_eco_sdk/$file" "$staged/$file"
  done
  [[ -f "$dev_eco_sdk/info/application_target_sdk_version.h" ]] || {
    echo "NOT_EXECUTED: missing DevEco NAPI header $dev_eco_sdk/info/application_target_sdk_version.h"
    return 77
  }
  cp "$dev_eco_sdk/info/application_target_sdk_version.h" "$staged/info/application_target_sdk_version.h"

  "$clangxx" -std=c++17 -fPIC -bundle -undefined dynamic_lookup \
    -I"$staged" -I"$ROOT/core/include" -I"$ROOT/harmony/entry/src/main/cpp" \
    "$ROOT/harmony/entry/src/main/cpp/CoreUdpVideoNapi.cpp" \
    "$ROOT/harmony/entry/src/main/cpp/CoreUdpVideoActiveBridge.cpp" \
    "$ROOT/harmony/entry/src/main/cpp/CoreWireNapi.cpp" \
    "$ROOT/harmony/entry/src/main/cpp/CoreWireActiveBridge.cpp" \
    "$ROOT/proto/conformance/udp-native-addon.cpp" "$core_archive" -o "$output" || {
      echo "RED: real Rust UDP/CoreWire NAPI addon compilation failed"
      return 1
    }
  [[ -f "$output" ]] || { echo 'RED: native UDP addon output missing after compile'; return 1; }
  native_addon="$output"
  return 0
}

echo "── Native Rust UDP/CoreWire NAPI addon ──"
prepare_native_addon
addon_status=$?
if [ "$addon_status" -ne 0 ]; then
  fail=1
else
  addon_status=0
fi

echo "── Swift (UDP private vectors) ──"
common_git="$(git -C "$ROOT" rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
common_root="${common_git%/.git}"
commercial_path="${SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH:-$common_root/.build/commercial-ffi/aarch64-apple-darwin/ffi-release}"
if [[ ! -s "$commercial_path/libsuperconnect_commercial.a" ]]; then
  echo "NOT_EXECUTED: Mac UDP Swift conformance needs an existing commercial verifier archive"
  echo "NOT_EXECUTED: commercial_path=$commercial_path"
  fail=1
else
SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH="$commercial_path" \
"$ROOT/mac/test-core-active.sh" --filter UdpVideoCodecConformance \
  || { echo "  ✗ Swift UDP conformance failed"; fail=1; }
fi

echo "── ArkTS (UDP private vectors, headless via Node) ──"
NODE="$(command -v node)"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found — install Node >= 22.7"; fail=1
elif [ "$addon_status" -ne 0 ]; then
  echo "  NOT_EXECUTED: native addon unavailable; ArkTS UDP conformance was not run"
else
  SC_UDP_NATIVE_ADDON="$native_addon" "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/proto/conformance/udp-private-conformance.mjs" \
    || { echo "  ✗ ArkTS UDP conformance failed"; fail=1; }

  echo "── ArkTS (UDP auxiliary lifecycle, headless via Node) ──"
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-udp-auxiliary-arkts.mjs" \
    || { echo "  ✗ ArkTS UDP auxiliary lifecycle failed"; fail=1; }
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "✓ Swift + ArkTS private protocol and lifecycle checks passed"
else
  echo "✗ private UDP conformance FAILED — see above"; exit 1
fi
