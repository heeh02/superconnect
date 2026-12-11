#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO_JAVA="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
if [[ -z "${JAVA_HOME:-}" && -x "$STUDIO_JAVA/bin/java" ]]; then
  export JAVA_HOME="$STUDIO_JAVA"
  export PATH="$JAVA_HOME/bin:$PATH"
fi
KOTLINC="${SC_ANDROID_KOTLINC:-/Applications/Android Studio.app/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
if [[ ! -x "$KOTLINC" ]]; then
  KOTLINC="$(command -v kotlinc || true)"
fi
if [[ -z "$KOTLINC" || ! -x "$KOTLINC" ]]; then
  print -u2 -- 'android_product_policy_missing_kotlinc'
  exit 1
fi

CHECK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-policy.XXXXXX")"
trap 'rm -rf "$CHECK_TMP"' EXIT

check_standard() {
  local source="$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/ProductPolicy.kt"
  if [[ ! -f "$source" ]]; then
    print -u2 -- "android_standard_missing_product_policy"
    return 1
  fi
  local probe="$CHECK_TMP/standard-probe.kt"
  local jar="$CHECK_TMP/standard-probe.jar"
  cat > "$probe" <<EOF
package com.superconnect.receiver

fun main() {
    check(!ProductPolicy.acceptsPeerLowLatency(false))
    check(ProductPolicy.acceptsPeerLowLatency(true))
    check(ProductPolicy.compositionMarker == "sc_android_standard_composition_v1")
    val profile = ProductPolicy.intentProductProfileV2.axes
    check(profile.localRoleBits == IntentV2Bits.ROLE_SINK)
    check(profile.sinkPresentationBits == IntentV2Bits.SINK_WINDOWED)
    val expectedInputs = IntentV2Bits.INPUT_REMOTE_CONTROL or IntentV2Bits.INPUT_VIEW_ONLY
    check(profile.inputPolicyBits == expectedInputs)
    check(profile.transportPreferenceBits == IntentV2Bits.TRANSPORT_RELIABLE)
    check(profile.topologyBits == IntentV2Bits.TOPOLOGY_DIRECT)
    val expectedSources = IntentV2Bits.SOURCE_EXTEND or IntentV2Bits.SOURCE_MIRROR or
        IntentV2Bits.SOURCE_PRIMARY
    check(profile.sourceTopologyBits == expectedSources)
}
EOF
  "$KOTLINC" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
    "$source" "$probe" -include-runtime -d "$jar"
  java -jar "$jar"
}

check_standard
[[ ! -e "$ROOT/android/app/src/free" ]] || {
  print -u2 -- 'android_retired_free_source_set_restored'; exit 1
}
print -- 'ok: Android Standard owns the full receiver/source policy'
