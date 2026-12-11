#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="$ROOT/.build/android-wire-host"
mkdir -p "$OUTPUT"

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; library="$OUTPUT/libsuperconnect_wire.dylib" ;;
  Darwin:x86_64) target=x86_64-apple-darwin; library="$OUTPUT/libsuperconnect_wire.dylib" ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; library="$OUTPUT/libsuperconnect_wire.so" ;;
  *) printf 'android_wire_host_unsupported: %s:%s\n' "$(uname -s)" "$(uname -m)" >&2; exit 1 ;;
esac

"$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release >&2
archive="$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a"
[[ -s "$archive" ]] || { printf 'android_wire_host_missing_archive: %s\n' "$archive" >&2; exit 1; }

cxx="${CXX:-$(command -v clang++ || command -v c++)}"
include_args=()
java_home="${JAVA_HOME:-}"
if [[ -n "$java_home" && -f "$java_home/include/jni.h" ]]; then
  include_args+=("-I$java_home/include")
  [[ -d "$java_home/include/darwin" ]] && include_args+=("-I$java_home/include/darwin")
  [[ -d "$java_home/include/linux" ]] && include_args+=("-I$java_home/include/linux")
else
  sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  jni_header="$(find "$sdk/ndk" -type f -path '*/sysroot/usr/include/jni.h' 2>/dev/null | sort -V | tail -1)"
  [[ -f "$jni_header" ]] || { printf 'android_wire_host_missing_jni_header\n' >&2; exit 1; }
  include_args+=("-idirafter" "$(dirname "$jni_header")")
fi

link_args=(-shared -fPIC)
[[ "$(uname -s)" == Darwin ]] && link_args=(-dynamiclib -framework Security)
"$cxx" -std=c++17 -O2 -Wall -Wextra -Werror -fvisibility=hidden \
  "${include_args[@]}" -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidAdmissionBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidAdmissionJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidAuthBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidAuthJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidCapabilityBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidCapabilityJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidCapabilityIntentV2Bridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidCapabilityIntentV2Jni.cpp" \
  "$ROOT/android/core-wire/src/AndroidInputOwnershipBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidInputOwnershipJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidListenerLifecycleBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidListenerLifecycleJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidReceiverProgressBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidReceiverProgressJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidReceiverPresentationBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidReceiverPresentationJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidMediaReceiverRecoveryBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidMediaReceiverRecoveryJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidSessionBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidSessionControlJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidSessionJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidSourceLifecycleBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidSourceLifecycleJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceSessionMarker.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceConnectionRecoveryBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceConnectionRecoveryJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceMediaRecoveryBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceMediaRecoveryJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceMediaLedgerBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidStandardSourceMediaLedgerJni.cpp" \
  "$ROOT/android/core-wire/src/AndroidWireBridge.cpp" \
  "$ROOT/android/core-wire/src/AndroidWireJni.cpp" "$archive" \
  "${link_args[@]}" -o "$library"

printf '%s\n' "$library"
