#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
JSON_JAR="${SC_ANDROID_HOST_JSON_JAR:-$STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-auth.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

for retired in AuthCompatibilityOracle.kt AuthCryptoTest.kt; do
  [[ ! -e "$ROOT/android/protocol/src/test/kotlin/com/superconnect/protocol/$retired" ]] ||
    { printf 'android_auth_compatibility_oracle_retained: %s\n' "$retired" >&2; exit 1; }
done
! rg -q '\bAuthCompatibilityOracle\b' "$ROOT/android/protocol/src" ||
  { printf 'android_auth_compatibility_oracle_identifier_retained\n' >&2; exit 1; }
! rg -q 'fun (hmac|verify|contextMac|contextPad|parseContext|decodeBase64)\b' \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/AuthCrypto.kt" ||
  { printf 'android_auth_legacy_text_context_retained\n' >&2; exit 1; }
# Adapter source hashes were intentionally retired after the auth completion and secret-owner P1
# fixes. They made every valid security change look like an authority violation while proving no
# behavior. The C++ bridge test below binds calls to the Rust ABI, the Kotlin parity fixtures bind
# canonical bytes, and the receiver lifecycle/Standard-session gates inject write, close, duplicate,
# late-completion and terminal cleanup failures. Those executable contracts are the authority seal.

library="$($ROOT/tools/build-android-wire-host.sh)"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_auth_host_unsupported\n' >&2; exit 1 ;;
esac

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidAuthBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_auth_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-auth-bridge-test"
"$TMP/core-auth-bridge-test"

"$KOTLINC" \
  -cp "$JSON_JAR" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/AuthCrypto.kt" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/AuthNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/AuthWireNative.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/AuthWireNativeCheck.kt" \
  "$ROOT/android/protocol/src/testFixtures/kotlin/com/superconnect/protocol/AuthNativeParityCheck.kt" \
  -include-runtime -d "$TMP/auth-parity.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/auth-parity.jar"

"$KOTLINC" \
  -cp "$JSON_JAR" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/WireBase64.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionHelloWireNative.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/SessionHelloWireNativeCheck.kt" \
  -include-runtime -d "$TMP/hello-wire.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -cp "$TMP/hello-wire.jar:$JSON_JAR" \
  com.superconnect.receiver.SessionHelloWireNativeCheckKt
