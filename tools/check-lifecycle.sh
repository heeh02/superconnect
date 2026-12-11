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
  JAVA_HOME="$JAVA_HOME_PATH" "$KOTLINC" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/FrameCodec.kt" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/InputCodec.kt" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/VideoFrameMeta.kt" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/WireNative.kt" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/AuthNative.kt" \
    "$ROOT/android/protocol/src/main/kotlin/com/superconnect/protocol/AuthCrypto.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/AdmissionNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityNegotiation.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Native.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Types.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2Reducer.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentV2WireMessage.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/CapabilityIntentProfileV2Models.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionCapabilityDriver.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MediaRecoveryNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionControlNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionHelloWireNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeKinds.generated.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ControlEnvelopeNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/AuthWireNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/DeviceInfo.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoConfigWireNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressRuntime.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverPresentationRuntime.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/InputOwnershipNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionAdmission.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionReducer.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ListenerNative.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ListenerLifecycle.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverListenerRuntime.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/TcpPeer.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/TcpConnectionBinding.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/TcpServerTransport.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverListeners.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/AndroidVideoCompatibility.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoSyncGate.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceivedVideoAccessUnit.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/WireBase64.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionArtifacts.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionControlWriter.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionFinalAckWriter.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionFrameOwnership.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionFrameRouter.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionInboundPump.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionTrust.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionRuntimeBinding.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SecureRecordMaterialOwner.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionRecoveryCallbacks.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/Session.kt" \
    "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverSessionHost.kt" \
    "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/TcpServerTransportCheck.kt" \
    "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/VideoSyncGateCheck.kt" \
    -cp "$ANDROID_JAR:$JSON_JAR" -include-runtime -d "$TMP/android-transport.jar" \
    && "$JAVA" -Dsuperconnect.wire.library="$host_wire_library" -cp "$TMP/android-transport.jar:$JSON_JAR" \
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
