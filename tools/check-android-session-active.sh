#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
export JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
JSON_JAR="${SC_ANDROID_HOST_JSON_JAR:-$STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-session.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_session_host_unsupported\n' >&2; exit 1 ;;
esac
bash "$ROOT/tools/build-core-ffi.sh" --target "$target" --profile ffi-release >/dev/null
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidSessionBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_session_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-session-bridge-test"
"$TMP/core-session-bridge-test"
library="$("$ROOT/tools/build-android-wire-host.sh")"
"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeKinds.generated.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionReducer.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/SessionReducerNativeCheck.kt" \
  -include-runtime -d "$TMP/session-reducer.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/session-reducer.jar"
"$KOTLINC" -cp "$JSON_JAR" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeKinds.generated.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeNative.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ControlEnvelopeNativeCheck.kt" \
  -include-runtime -d "$TMP/control-envelope.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -Dsuperconnect.repo.root="$ROOT" \
  -cp "$TMP/control-envelope.jar:$JSON_JAR" \
  com.superconnect.receiver.ControlEnvelopeNativeCheckKt
printf 'android_session_active_ok\n'
