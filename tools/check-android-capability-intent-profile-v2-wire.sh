#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
if [[ -n "${KOTLINC:-}" ]]; then
  KOTLINC="$KOTLINC"
elif command -v kotlinc >/dev/null 2>&1; then
  KOTLINC="$(command -v kotlinc)"
else
  KOTLINC="$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc"
fi
if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then
  JAVA="$JAVA_HOME/bin/java"
elif [[ -x "$STUDIO/Contents/jbr/Contents/Home/bin/java" ]]; then
  export JAVA_HOME="$STUDIO/Contents/jbr/Contents/Home"
  JAVA="$JAVA_HOME/bin/java"
else
  JAVA="$(command -v java)"
fi
[[ -x "$KOTLINC" && -x "$JAVA" ]] || { printf 'android_kotlin_toolchain_missing\n' >&2; exit 73; }
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-intent-profile-v2.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$MAIN/CapabilityIntentV2Native.kt" \
  "$MAIN/CapabilityIntentV2Types.kt" \
  "$MAIN/CapabilityIntentV2WireMessage.kt" \
  "$MAIN/CapabilityIntentProfileV2Models.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/CapabilityIntentV2NativeWireCheck.kt" \
  -include-runtime -d "$TMP/intent-profile-v2-wire.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/intent-profile-v2-wire.jar"

grep -Fq 'CapabilityIntentV2Native.decodeProfileWire(source)' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.encodeProfileWire(' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.decodeProfileWire(source)' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.encodeProfileWire(' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceCapabilityDriver.kt"
grep -Fq 'intentProductProfileV2' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/ProductPolicy.kt"
[[ ! -e "$MAIN/CapabilityIntentProfileV2WireCodec.kt" ]] || {
  printf 'android_duplicate_intent_profile_v2_codec_source\n' >&2; exit 1; }
if rg -q 'CapabilityIntentProfileV2WireCodec' "$MAIN"; then
  printf 'android_duplicate_intent_profile_v2_codec_token\n' >&2; exit 1
fi
if rg -q 'fun encodeProfileWire\([^)]*(PeerCapabilityProfileV2|CapabilityIntentProfileV2PeerAdvertisement)|fun decodeProfileWire\([^)]*\): CapabilityIntentProfileV2ProductAdvertisement' \
  "$MAIN/CapabilityIntentV2Native.kt"; then
  printf 'android_capability_intent_profile_v2_reversed_profile_direction\n' >&2
  exit 1
fi
JNI="$ROOT/android/core-wire/src/AndroidCapabilityIntentV2Jni.cpp"
for symbol in nativeEncodeProfileWire nativeDecodeProfileWire; do
  rg -q "Java_com_superconnect_receiver_CapabilityIntentV2Native_${symbol}([^A-Za-z0-9_]|$)" "$JNI" || {
    printf 'android_capability_intent_profile_v2_codec_jni_missing: %s\n' "$symbol" >&2; exit 1; }
done

printf 'ok: Android profile v2 uses canonical Rust raw-byte codec and Product-to-Peer direction\n'
