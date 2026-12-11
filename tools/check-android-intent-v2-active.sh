#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-intent-v2-active.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_intent_v2_host_unsupported\n' >&2; exit 1 ;;
esac

bash "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release >/dev/null
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidCapabilityIntentV2Bridge.cpp" \
  "$ROOT/android/core-wire/tests/core_capability_intent_v2_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-capability-intent-v2-bridge-test"
"$TMP/core-capability-intent-v2-bridge-test"

library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Native.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2WireMessage.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Reducer.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/CapabilityIntentV2ActiveCheck.kt" \
  -include-runtime -d "$TMP/intent-v2-active.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/intent-v2-active.jar"

MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
if rg -q 'CapabilityIntentV2Shadow|shadowObserver|shadow mismatch|shadow unavailable' "$MAIN"; then
  printf 'android_intent_v2_shadow_still_in_product\n' >&2
  exit 1
fi
grep -Fq 'CapabilityIntentV2Reducer' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.decodeWire' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.decodeProfileWire' "$MAIN/SessionCapabilityDriver.kt"
printf 'ok: Android capability intent v2 selector is Rust-active\n'
