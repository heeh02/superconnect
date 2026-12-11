#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-standard-recovery.XXXXXX")"
trap 'rm -rf -- "$TMP_ROOT"' EXIT INT TERM

latest_directory() {
  find "$1" -mindepth 1 -maxdepth 1 -type d -print 2>/dev/null | LC_ALL=C sort -V | tail -1
}

NDK="${SC_ANDROID_NDK_ROOT:-$(latest_directory "$SDK/ndk")}"
CMAKE_ROOT="$(latest_directory "$SDK/cmake")"
CMAKE_BIN="${SC_ANDROID_CMAKE_BIN:-$CMAKE_ROOT/bin/cmake}"
NINJA_BIN="${SC_ANDROID_NINJA_BIN:-$CMAKE_ROOT/bin/ninja}"
TOOLCHAIN="$NDK/build/cmake/android.toolchain.cmake"
PREBUILT="$(latest_directory "$NDK/toolchains/llvm/prebuilt")"
NM_BIN="${SC_ANDROID_LLVM_NM_BIN:-$PREBUILT/bin/llvm-nm}"
STRINGS_BIN="${SC_ANDROID_LLVM_STRINGS_BIN:-$PREBUILT/bin/llvm-strings}"
for required in "$CMAKE_BIN" "$NINJA_BIN" "$NM_BIN" "$STRINGS_BIN"; do
  [[ -x "$required" ]] || { printf 'android_standard_recovery_missing_tool: %s\n' "$required" >&2; exit 1; }
done
[[ -f "$TOOLCHAIN" ]] || { printf 'android_standard_recovery_missing_tool: %s\n' "$TOOLCHAIN" >&2; exit 1; }

BUILD="$TMP_ROOT/build"
"$CMAKE_BIN" -S "$ROOT/android/core-wire" -B "$BUILD" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" \
  -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" -DANDROID_ABI=arm64-v8a \
  -DANDROID_PLATFORM=android-24 -DSC_REPO_ROOT="$ROOT" \
  -DSC_ANDROID_STANDARD_SOURCE_SESSION=ON
"$CMAKE_BIN" --build "$BUILD" --target superconnect_wire
LIBRARY="$BUILD/libsuperconnect_wire.so"
[[ -s "$LIBRARY" ]] || { printf 'android_standard_recovery_library_missing\n' >&2; exit 1; }

"$NINJA_BIN" -C "$BUILD" -t commands superconnect_wire > "$TMP_ROOT/commands"
if grep -Eq 'CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER=|SC_CORE_AR_BIN=' \
  "$TMP_ROOT/commands"; then
  printf 'android_standard_recovery_ambient_core_tool_override\n' >&2
  exit 1
fi
grep -Fq -- '--variant full' "$TMP_ROOT/commands" || {
  printf 'android_standard_recovery_not_using_full_core\n' >&2; exit 1
}
grep -Fq 'core-ffi-output/standard' "$TMP_ROOT/commands" || {
  printf 'android_standard_recovery_unkeyed_output\n' >&2; exit 1
}
grep -Fq 'core-ffi-cargo-target/standard' "$TMP_ROOT/commands" || {
  printf 'android_standard_recovery_unkeyed_cargo_target\n' >&2; exit 1
}
[[ -s "$BUILD/core-ffi-output/standard/aarch64-linux-android/ffi-release/libsuperconnect_core.a" ]] || {
  printf 'android_standard_recovery_archive_missing\n' >&2; exit 1
}

"$NM_BIN" -D --defined-only "$LIBRARY" | awk '{print $NF}' > "$TMP_ROOT/dynamic"
"$NM_BIN" --defined-only "$LIBRARY" | awk '{print $NF}' > "$TMP_ROOT/all"
"$STRINGS_BIN" "$LIBRARY" > "$TMP_ROOT/strings"
facts=(
  sc_android_standard_connection_recovery_active_marker_v1
  Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeAbiVersion
  Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeNew
  Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeApply
  Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeSnapshot
  Java_com_superconnect_receiver_StandardSourceConnectionRecoveryNative_nativeFree
  sc_connection_recovery_new_v1 sc_connection_recovery_apply_v1
  sc_connection_recovery_snapshot_v1 sc_connection_recovery_free_v1
  sc_android_standard_source_media_recovery_active_marker_v1
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeAbiVersion
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeNew
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeApply
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeSnapshot
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeFree
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeEncodeWire
  Java_com_superconnect_receiver_MediaRecoveryNative_nativeDecodeWire
  sc_media_recovery_new_v1 sc_media_recovery_apply_v1
  sc_media_recovery_snapshot_v1 sc_media_recovery_free_v1
  sc_android_media_receiver_recovery_active_marker_v1
  Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeAbiVersion
  Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeNew
  Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeApply
  Java_com_superconnect_receiver_MediaReceiverRecoveryNative_nativeFree
  sc_media_receiver_new_v1 sc_media_receiver_free_v1 sc_media_receiver_apply_v1
  sc_media_recovery_wire_encode_v1 sc_media_recovery_wire_decode_v1
)
for fact in "${facts[@]}"; do
  for surface in dynamic all strings; do
    grep -Fxq "$fact" "$TMP_ROOT/$surface" || {
      printf 'android_standard_recovery_fact_missing: %s:%s\n' "$surface" "$fact" >&2; exit 1
    }
  done
done
for source in AndroidStandardSourceConnectionRecoveryBridge.cpp AndroidStandardSourceConnectionRecoveryJni.cpp \
  AndroidStandardSourceMediaRecoveryBridge.cpp AndroidStandardSourceMediaRecoveryJni.cpp \
  AndroidMediaReceiverRecoveryBridge.cpp AndroidMediaReceiverRecoveryJni.cpp; do
  grep -Fq "$source" "$TMP_ROOT/commands" || {
    printf 'android_standard_recovery_graph_missing: %s\n' "$source" >&2; exit 1
  }
done

if "$CMAKE_BIN" -S "$ROOT/android/core-wire" -B "$TMP_ROOT/off" -G Ninja \
  -DCMAKE_TOOLCHAIN_FILE="$TOOLCHAIN" -DCMAKE_MAKE_PROGRAM="$NINJA_BIN" \
  -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24 -DSC_REPO_ROOT="$ROOT" \
  -DSC_ANDROID_STANDARD_SOURCE_SESSION=OFF > "$TMP_ROOT/off.log" 2>&1; then
  printf 'android_standard_recovery_off_graph_configured\n' >&2; exit 1
fi
grep -Fq 'android_standard_source_session_required' "$TMP_ROOT/off.log" || {
  printf 'android_standard_recovery_off_diagnostic_missing\n' >&2; exit 1
}

printf '%s\n' 'ok: Android Standard recovery runtime is physically linked to the full Rust core'
