#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-listener.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

oracle="$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ListenerLifecycleCompatibilityOracle.kt"
if [[ -e "$oracle" ]] || rg -q '\bListenerLifecycleCompatibilityOracle\b' "$ROOT/android/app/src"; then
  printf 'android_listener_compatibility_oracle_retained\n' >&2
  exit 1
fi

library="$($ROOT/tools/build-android-wire-host.sh)"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_listener_host_unsupported\n' >&2; exit 1 ;;
esac

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidListenerLifecycleBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_listener_lifecycle_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-listener-bridge-test"
"$TMP/core-listener-bridge-test"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ListenerNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ListenerLifecycle.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverListenerRuntime.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ListenerLifecycleNativeCheck.kt" \
  -include-runtime -d "$TMP/listener-parity.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/listener-parity.jar"

if rg -q 'wiredRetryAttempt|WIRED_RETRY_DELAYS_MS|scheduleWiredRetry' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverListenerOwner.kt"; then
  printf 'android_listener_duplicate_kotlin_retry_policy\n' >&2
  exit 1
fi
if rg -q 'if \(address\.isEmpty\(\)\) return' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/WirelessService.kt"; then
  printf 'android_wireless_empty_address_is_not_unavailable\n' >&2
  exit 1
fi
grep -Fq 'publishWifiAddress("", force = true)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/WirelessService.kt"
grep -Fq 'onWifiAddressChanged = { address ->' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverListenerOwner.kt"
grep -Fq 'ListenerNative.nativeApply' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ListenerLifecycle.kt"
printf 'ok: Android receiver listener lifecycle is Rust-authoritative\n'
