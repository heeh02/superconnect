#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-receiver-presentation.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

library="$($ROOT/tools/build-android-wire-host.sh)"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_receiver_presentation_host_unsupported\n' >&2; exit 1 ;;
esac

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidReceiverPresentationBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_receiver_presentation_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-receiver-presentation-bridge-test"
"$TMP/core-receiver-presentation-bridge-test"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputOwnershipNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputOwnershipRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationCopy.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/AndroidReceiverPresentationOwner.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverPresentationNativeCheck.kt" \
  -include-runtime -d "$TMP/receiver-presentation.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/receiver-presentation.jar"

[[ ! -e "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverUiStatus.kt" ]] || {
  printf 'android_receiver_presentation_legacy_status_is_product_code\n' >&2
  exit 1
}
if rg -q 'ReceiverUiStatus|ReceiverUiPhase|receiverUiStatus' \
  "$ROOT/android/app/src/main/kotlin"; then
  printf 'android_receiver_presentation_legacy_decision_has_product_callers\n' >&2
  exit 1
fi
MAIN="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
grep -Fq 'ReceiverPresentationFact.listenerStarting' "$MAIN/ReceiverListenerOwner.kt"
grep -Fq 'ReceiverPresentationFact.listenerListening' "$MAIN/ReceiverListenerOwner.kt"
grep -Fq 'ReceiverPresentationFact.admissionAccepted' "$MAIN/ReceiverSessionHost.kt"
grep -Fq 'ReceiverPresentationFact.capabilityCommitted' "$MAIN/ReceiverSessionHost.kt"
grep -Fq 'ReceiverPresentationFact.mediaProgress' "$MAIN/AndroidReceiverPresentationOwner.kt"
grep -Fq 'ReceiverPresentationFact.inputRemote' "$MAIN/AndroidReceiverPresentationOwner.kt"
runtime_owners="$(rg -n '= ReceiverPresentationRuntime\(' "$MAIN" | wc -l | tr -d '[:space:]')"
[[ "$runtime_owners" == 1 ]] || {
  printf 'android_receiver_presentation_runtime_owner_count: %s\n' "$runtime_owners" >&2
  exit 1
}
printf 'ok: Android receiver presentation has one active Rust owner and typed fact edges\n'
