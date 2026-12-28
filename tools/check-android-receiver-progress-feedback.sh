#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-progress-feedback.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
library="$($ROOT/tools/build-android-wire-host.sh)"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressRuntime.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressFeedbackPublisher.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverProgressFeedbackCheck.kt" \
  -include-runtime -d "$TMP/receiver-progress-feedback.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/receiver-progress-feedback.jar"

jni="$ROOT/android/core-wire/src/AndroidReceiverProgressJni.cpp"
session_control_writer="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/SessionControlWriter.kt"
source_session="$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceSessionDriver.kt"
source_ingress="$ROOT/android/app/src/standard/kotlin/com/superconnect/receiver/StandardSourceSecureIngress.kt"
[[ "$(grep -o 'sc_keyframe_request_wire_encode_v1(' "$jni" | wc -l | tr -d ' ')" == 2 ]]
[[ "$(grep -o 'sc_keyframe_request_wire_decode_v1(' "$jni" | wc -l | tr -d ' ')" == 1 ]]
grep -Fq 'ReceiverProgressNative.nativeEncodeKeyframeRequest(0)' "$session_control_writer"
grep -Fq 'ReceiverProgressNative.nativeDecodeKeyframeRequest(payload)' "$source_ingress"
if grep -Fq 'ReceiverProgressNative.nativeDecodeKeyframeRequest(payload)' "$source_session"; then
  printf 'android_keyframe_request_bypasses_secure_ingress\n' >&2; exit 1
fi
if grep -Rq '"type":"request_keyframe"' \
  "$ROOT/android/app/src/main" "$ROOT/android/app/src/standard" "$ROOT/android/core-wire/src"; then
  printf 'android_keyframe_request_manual_wire_authority_present\n' >&2; exit 1
fi

receiver="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver"
grep -Fq 'selected.first.trySendReceiverProgress(payload) { draft ->' "$receiver/ReceiverSessionHost.kt"
grep -Fq 'sendApplicationFrame(Channel.CONTROL.value, 0, draft)' "$receiver/ReceiverSessionHost.kt"
grep -Fq 'reducer.sealFrame(channel, flags, payload)' "$receiver/Session.kt"
grep -Fq 'frameWriter.send(record, null, null)' "$receiver/Session.kt"
grep -Fq 'pendingProgress = draft' "$receiver/TcpPeer.kt"
grep -Fq 'outbound.removeFirst()' "$receiver/TcpPeer.kt"
if grep -Fq 'sealApplicationFrame(' "$receiver/ReceiverSessionHost.kt" ||
   grep -Eq 'OutboundClass.ReceiverProgress|takeNextLocked' "$receiver/TcpPeer.kt"; then
  printf 'android_receiver_reorders_final_records\n' >&2; exit 1
fi
grep -Fq 'setOnFrameRenderedListener' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoDecoder.kt"
printf 'ok: Android receiver progress feedback is reliable, replaceable and presentation-honest\n'
