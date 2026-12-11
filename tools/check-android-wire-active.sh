#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
"$ROOT/tools/check-android-wire-boundary.sh"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-wire.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

library="$($ROOT/tools/build-android-wire-host.sh)"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_wire_host_unsupported\n' >&2; exit 1 ;;
esac
"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidWireBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_wire_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-wire-bridge-test"
"$TMP/core-wire-bridge-test"

"$KOTLINC" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/FrameCodec.kt" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/InputCodec.kt" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/VideoFrameMeta.kt" \
  "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/WireNative.kt" \
  "$ROOT/android/protocol/src/testFixtures/kotlin/com/superconnect/protocol/WireNativeParityCheck.kt" \
  -include-runtime -d "$TMP/wire-parity.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/wire-parity.jar"
