#!/bin/zsh
# Cross-platform receiver lifecycle conformance. ArkTS and Kotlin execute the same transition vectors.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
NODE="${NODE:-$(command -v node)}"
ANDROID_STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
KOTLINC="${KOTLINC:-$ANDROID_STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA_HOME_PATH="${JAVA_HOME:-$ANDROID_STUDIO/Contents/jbr/Contents/Home}"
JAVA="${JAVA:-$JAVA_HOME_PATH/bin/java}"
ANDROID_SDK="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
ANDROID_JAR="${ANDROID_JAR:-$ANDROID_SDK/platforms/android-35/android.jar}"
JSON_JAR="${JSON_JAR:-${SC_ANDROID_HOST_JSON_JAR:-$ANDROID_STUDIO/Contents/plugins/grazie/lib/org.json-json.jar}}"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-lifecycle.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
fail=0
android_transport=0
for arg in "$@"; do
  case "$arg" in
    --android-transport) android_transport=1 ;;
    *) echo "unknown option: $arg"; exit 2 ;;
  esac
done

echo "── Harmony active admission NAPI boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-core-session-admission-arkts.mjs" \
    || { echo "  ✗ Harmony admission NAPI fail-closed check failed"; fail=1; }
fi

echo "── Harmony active ScSession NAPI boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-core-session-runtime-arkts.mjs" \
    || { echo "  ✗ Harmony ScSession NAPI boundary failed"; fail=1; }
fi

echo "── Harmony active capability NAPI boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-core-capability-runtime-arkts.mjs" \
    || { echo "  ✗ Harmony capability NAPI boundary failed"; fail=1; }
fi

echo "── Harmony active listener lifecycle NAPI boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-core-listener-runtime-arkts.mjs" \
    || { echo "  ✗ Harmony listener NAPI fail-closed check failed"; fail=1; }
fi

echo "── Harmony admission timer token boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-admission-timer-driver-arkts.mjs" \
    || { echo "  ✗ Harmony admission timer token check failed"; fail=1; }
fi

echo "── Harmony video submission policy (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-video-submission-policy-arkts.mjs" \
    || { echo "  ✗ Harmony video submission policy failed"; fail=1; }
fi

echo "── Harmony recovery anchor transaction (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-recovery-anchor-arkts.mjs" \
    || { echo "  ✗ Harmony recovery anchor transaction failed"; fail=1; }
fi

echo "── Harmony client release lifecycle (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-client-release-arkts.mjs" \
    || { echo "  ✗ Harmony client release lifecycle failed"; fail=1; }
fi

echo "── Harmony exact byte-view send boundary (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-exact-byte-view-arkts.mjs" \
    || { echo "  ✗ Harmony exact byte-view boundary failed"; fail=1; }
fi

echo "── Harmony decoder fatal lifecycle (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-decoder-fatal-arkts.mjs" \
    || { echo "  ✗ Harmony decoder fatal lifecycle failed"; fail=1; }
fi

echo "── Harmony receiver media progress (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  "$NODE" --experimental-transform-types --no-warnings \
    "$ROOT/shared/lifecycle/check-receiver-progress-arkts.mjs" \
    || { echo "  ✗ Harmony receiver progress failed"; fail=1; }
fi

echo "── Harmony typed receiver presentation (ArkTS) ──"
if [ -z "$NODE" ]; then
  echo "  ✗ node not found"; fail=1
else
  zsh "$ROOT/tools/check-harmony-receiver-presentation.sh" \
    || { echo "  ✗ Harmony receiver presentation failed"; fail=1; }
fi

echo "── SessionAdmission (Kotlin) ──"
bash "$ROOT/tools/check-android-admission-active.sh" \
  || { echo "  ✗ Android Rust-active admission failed"; fail=1; }
echo "── ListenerLifecycle (Kotlin) ──"
bash "$ROOT/tools/check-android-listener-active.sh" \
  || { echo "  ✗ Android Rust-active listener failed"; fail=1; }

if [ "$android_transport" -eq 1 ]; then
  echo "── Android transport concurrency ──"
  host_wire_library="$($ROOT/tools/build-android-wire-host.sh)" \
    || { echo "  ✗ Android host wire runtime failed"; fail=1; host_wire_library=""; }
  # Exercise the real authenticated TCP initiator against the actual receiver.
  # Both are built from the same production source sets as the Android app.
  JAVA_HOME="$JAVA_HOME_PATH" "$KOTLINC" -jvm-target 17 \
    "$ROOT/android/protocol/src/main/kotlin"/**/*.kt \
    "$ROOT/android/app/src/main/kotlin"/**/*.kt \
    "$ROOT/android/app/src/standard/kotlin"/**/*.kt \
    "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/BuildConfigHostStub.kt" \
    "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/TcpServerTransportCheck.kt" \
    "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/VideoSyncGateCheck.kt" \
    -cp "$ANDROID_JAR:$JSON_JAR" -include-runtime -d "$TMP/android-transport.jar" \
    && "$JAVA" -Dsuperconnect.wire.library="$host_wire_library" -cp "$TMP/android-transport.jar:$JSON_JAR:$ANDROID_JAR" \
      com.superconnect.receiver.TcpServerTransportCheckKt \
    || { echo "  ✗ Android transport check failed"; fail=1; }
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "✓ receiver lifecycle implementations conform"
else
  echo "✗ receiver lifecycle conformance FAILED"
  exit 1
fi
