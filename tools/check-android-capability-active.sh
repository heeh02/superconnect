#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
JSON_JAR="${JSON_JAR:-$STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-capability.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_capability_host_unsupported\n' >&2; exit 1 ;;
esac
bash "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release >/dev/null
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidCapabilityBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_capability_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-capability-bridge-test"
"$TMP/core-capability-bridge-test"

library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNegotiation.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Native.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2WireMessage.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Reducer.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/CapabilityNegotiationNativeCheck.kt" \
  -include-runtime -d "$TMP/capability.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/capability.jar"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNegotiation.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Native.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Reducer.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2WireMessage.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionHelloWireNative.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/SessionCapabilityDriverCheck.kt" \
  -cp "$JSON_JAR" -include-runtime -d "$TMP/capability-driver.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -cp "$TMP/capability-driver.jar:$JSON_JAR" \
  com.superconnect.receiver.SessionCapabilityDriverCheckKt

grep -q 'SessionCapabilityDriver' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/Session.kt"
grep -Fq 'peerVersion = value.capabilityVersion' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt"
grep -q 'CapabilityNative.decodeWire' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt"
grep -q 'sc_capability_wire_encode_v1' "$ROOT/android/core-wire/src/AndroidCapabilityJni.cpp"
grep -q 'sc_capability_wire_decode_v1' "$ROOT/android/core-wire/src/AndroidCapabilityJni.cpp"
if rg -q 'capabilityEnvelope|java\.lang\.Long\.toUnsignedString' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt"; then
  printf 'android_capability_manual_wire_still_in_product\n' >&2; exit 1
fi
grep -Fq 'intentV2 = value.capabilityIntentVersion == INTENT_NEGOTIATION_VERSION' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt"
if rg -q 'CapabilityIntentV2Shadow|shadowObserver' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"; then
  printf 'android_capability_intent_v2_shadow_still_in_product\n' >&2
  exit 1
fi
printf 'ok: Android active Rust capability v1 fallback and intent v2 selector\n'
