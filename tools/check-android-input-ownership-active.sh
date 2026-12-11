#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-input-ownership.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_input_ownership_host_unsupported\n' >&2; exit 1 ;;
esac

bash "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release >/dev/null
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidInputOwnershipBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_input_ownership_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-input-ownership-bridge-test"
"$TMP/core-input-ownership-bridge-test"

library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputOwnershipNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionControlNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputOwnershipRuntime.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/InputOwnershipNativeCheck.kt" \
  -include-runtime -d "$TMP/input-ownership.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/input-ownership.jar"

grep -Fq 'InputOwnershipNative.nativeEncodeInputReset(reason) ?: return false' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionHost.kt"
if rg -q '"input_reset"|JSONObject\(\).*input_reset' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionHost.kt"; then
  printf 'android_input_reset_manual_wire_present\n' >&2
  exit 1
fi
grep -Fq 'SessionControlNative.nativeDecode(payload)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionFrameRouter.kt" \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceSessionDriver.kt"
for token in 'JSONObject().put("type", "ping")' 'JSONObject().put("type", "pong")' \
  'JSONObject().put("type", "bye")' '{"type":"ping"' '{"type":"pong"' '{"type":"bye"'; do
  if rg -Fq "$token" "$ROOT/android/app/src/main" "$ROOT/android/app/src/standard"; then
    printf 'android_session_control_manual_wire_present:%s\n' "$token" >&2; exit 1
  fi
done
grep -Fq 'ownership.routeInput' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputSender.kt"
grep -Fq 'KeyEvent.KEYCODE_ALT_RIGHT' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/KeyboardHandler.kt"
grep -Fq 'escapeGesture("right_alt")' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt"
grep -Fq 'ownership.connectionLost(generation)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt"
if rg -q '@Volatile var authorized|sender\.authorized' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"; then
  printf 'android_input_ownership_legacy_boolean_gate_present\n' >&2
  exit 1
fi
printf 'ok: Android input ownership is Rust-authoritative and locally escapable\n'
