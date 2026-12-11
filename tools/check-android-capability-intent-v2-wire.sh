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
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-intent-v2-wire.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Native.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2WireMessage.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/CapabilityIntentV2NativeWireCheck.kt" \
  -include-runtime -d "$TMP/intent-v2-wire.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/intent-v2-wire.jar"

MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
grep -Fq 'CapabilityIntentV2Native.decodeWire(source)' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.encodeWire(' "$MAIN/SessionCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.decodeWire(source)' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceCapabilityDriver.kt"
grep -Fq 'CapabilityIntentV2Native.encodeWire(message)' \
  "$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceCapabilityDriver.kt"
for removed in CapabilityIntentV2WireCodec.kt CapabilityIntentV2FlatObjectParser.kt \
  CapabilityIntentProfileV2WireCodec.kt; do
  [[ ! -e "$MAIN/$removed" ]] || { printf 'android_duplicate_intent_v2_codec_source: %s\n' "$removed" >&2; exit 1; }
done
PRODUCTION_ROOTS=(
  "$ROOT/android/app/src/main/kotlin"
  "$ROOT/android/app/src/standard/kotlin"
)
REMOVED_CODEC_TOKENS=( CapabilityIntentV2WireCodec CapabilityIntentV2FlatObjectParser
  CapabilityIntentV2Scalar CapabilityIntentProfileV2WireCodec )
forbid_removed_codec_tokens() {
  local token
  for token in "${REMOVED_CODEC_TOKENS[@]}"; do
    if rg -q -w --glob '*.kt' "$token" "$@"; then
      printf 'android_duplicate_intent_v2_codec_token: %s\n' "$token" >&2
      return 1
    fi
  done
}
forbid_removed_codec_tokens "${PRODUCTION_ROOTS[@]}" || exit 1
for token in "${REMOVED_CODEC_TOKENS[@]}"; do
  mkdir -p "$TMP/$token"
  printf 'val leaked = %s\n' "$token" > "$TMP/$token/Leak.kt"
  if forbid_removed_codec_tokens "$TMP/$token" >"$TMP/$token.log" 2>&1; then
    printf 'android_duplicate_intent_v2_codec_negative_accepted: %s\n' "$token" >&2
    exit 1
  fi
  grep -Fq "android_duplicate_intent_v2_codec_token: $token" "$TMP/$token.log"
done
JNI="$ROOT/android/core-wire/src/AndroidCapabilityIntentV2Jni.cpp"
for symbol in nativeEncodeWire nativeDecodeWire; do
  rg -q "Java_com_superconnect_receiver_CapabilityIntentV2Native_${symbol}([^A-Za-z0-9_]|$)" "$JNI" || {
    printf 'android_capability_intent_v2_codec_jni_missing: %s\n' "$symbol" >&2; exit 1; }
done
python3 "$ROOT/tools/check-android-capability-intent-codec-authority.py" --self-test \
  "$JNI" "$MAIN/CapabilityIntentV2Native.kt"

check_two_call_contract() {
  local source="$1"
  rg -q 'encode\(&input, static_cast<std::uint8_t\*>\(nullptr\), 0, &needed\)' "$source" &&
    rg -q 'const auto expected_needed = needed;' "$source" &&
    rg -q 'expected_needed, &needed\);' "$source" &&
    rg -q 'status == SC_OK && needed == expected_needed' "$source" &&
    rg -q 'exact \? 0 : JNI_ABORT' "$source"
}
check_two_call_contract "$JNI" || {
  printf 'android_capability_intent_v2_non_exact_two_call_encode\n' >&2; exit 1; }
sed 's/status == SC_OK && needed == expected_needed/status == SC_OK/' "$JNI" \
  > "$TMP/non-exact-two-call.cpp"
if check_two_call_contract "$TMP/non-exact-two-call.cpp"; then
  printf 'android_capability_intent_v2_two_call_negative_accepted\n' >&2; exit 1
fi

printf 'ok: Android capability intent v2 uses canonical Rust raw-byte codec vectors\n'
