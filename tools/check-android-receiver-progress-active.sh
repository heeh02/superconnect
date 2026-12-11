#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
STUDIO="${ANDROID_STUDIO:-/Applications/Android Studio.app}"
JAVA_HOME="${JAVA_HOME:-$STUDIO/Contents/jbr/Contents/Home}"
export JAVA_HOME
KOTLINC="${KOTLINC:-$STUDIO/Contents/plugins/Kotlin/kotlinc/bin/kotlinc}"
JAVA="$JAVA_HOME/bin/java"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-receiver-progress.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

library="$($ROOT/tools/build-android-wire-host.sh)"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64) target=aarch64-apple-darwin; link_args=(-framework Security) ;;
  Darwin:x86_64) target=x86_64-apple-darwin; link_args=(-framework Security) ;;
  Linux:x86_64) target=x86_64-unknown-linux-gnu; link_args=() ;;
  *) printf 'android_receiver_progress_host_unsupported\n' >&2; exit 1 ;;
esac

"${CXX:-clang++}" -std=c++17 -Wall -Wextra -Werror \
  -I"$ROOT/core/include" -I"$ROOT/android/core-wire/include" \
  "$ROOT/android/core-wire/src/AndroidReceiverProgressBridge.cpp" \
  "$ROOT/android/core-wire/tests/core_receiver_progress_bridge_test.cpp" \
  "$ROOT/.build/core-ffi/$target/ffi-release/libsuperconnect_core.a" \
  "${link_args[@]}" -o "$TMP/core-receiver-progress-bridge-test"
"$TMP/core-receiver-progress-bridge-test"

"$KOTLINC" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoConfigWireNative.kt" \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverProgressRuntime.kt" \
  "$ROOT/android/app/src/testFixtures/kotlin/com/superconnect/receiver/ReceiverProgressNativeCheck.kt" \
  -include-runtime -d "$TMP/receiver-progress.jar"
"$JAVA" -Dsuperconnect.wire.library="$library" -jar "$TMP/receiver-progress.jar"

grep -Fq 'setOnFrameRenderedListener' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoDecoder.kt"
grep -Fq 'receiverProgress.receiverComplete' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt"
grep -Fq 'c.queueInputBuffer' "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoDecoder.kt"
grep -Fq 'c.releaseOutputBuffer(outIdx, true)' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoDecoder.kt"

presented_calls="$(rg -c 'onPresented\?\.invoke' \
  "$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/VideoDecoder.kt")"
[[ "$presented_calls" == 1 ]] || {
  printf 'android_presented_fact_not_exclusive_to_surface_callback: %s\n' "$presented_calls" >&2
  exit 1
}

# Presentation remains a fact of the unique Surface-backed MediaCodec callback, but the
# product owner is ReceiverDecoderRecoveryCallbacks rather than MainActivity. Keep this
# binding narrow so a direct receiverProgress.presented call or a renamed/unwired owner cannot
# make the gate green without proving the production callback chain.
presented_owner="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverDecoderRecoveryCallbacks.kt"
[[ -f "$presented_owner" ]] || {
  printf 'android_presented_fact_owner_missing: %s\n' "$presented_owner" >&2
  exit 1
}
grep -Fq 'decoder.onPresented = { fact ->' "$presented_owner" || {
  printf 'android_presented_fact_owner_callback_missing\n' >&2
  exit 1
}
presented_owner_calls="$(rg -F -c 'progress.presented(fact.generation, fact.sourceFrameId)' \
  "$presented_owner" || true)"
[[ "$presented_owner_calls" == 1 ]] || {
  printf 'android_presented_fact_owner_call_not_unique: %s\n' "$presented_owner_calls" >&2
  exit 1
}
grep -Fq 'publishPresented()' "$presented_owner" || {
  printf 'android_presented_fact_owner_publish_missing\n' >&2
  exit 1
}
main_activity="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/MainActivity.kt"
recovery_lifecycle="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverMediaRecoveryLifecycle.kt"
decoder_factory="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverMediaDecoderFactory.kt"
session_lifecycle="$ROOT/android/app/src/main/kotlin/com/superconnect/receiver/ReceiverAuthorizedSessionLifecycle.kt"
grep -Fq 'private val receiverRecovery = ReceiverMediaRecoveryLifecycle(' "$main_activity" || {
  printf 'android_receiver_recovery_owner_not_constructed\n' >&2
  exit 1
}
grep -Fq 'private val receiverSession = ReceiverAuthorizedSessionLifecycle(' "$main_activity" || {
  printf 'android_receiver_session_lifecycle_not_constructed\n' >&2
  exit 1
}
[[ -f "$session_lifecycle" ]] || {
  printf 'android_receiver_session_lifecycle_missing\n' >&2
  exit 1
}
grep -Fq 'receiverSession.begin(generation)' "$main_activity" || {
  printf 'android_receiver_session_lifecycle_begin_missing\n' >&2
  exit 1
}
grep -Fq 'receiverSession.endIfCurrent(generation)' "$main_activity" || {
  printf 'android_receiver_session_lifecycle_end_missing\n' >&2
  exit 1
}
grep -Fq 'receiverSession.close()' "$main_activity" || {
  printf 'android_receiver_session_lifecycle_close_missing\n' >&2
  exit 1
}
for fact in \
  'generationGate.begin(generation)' \
  'generationGate.endIfCurrent(generation)' \
  'progressFeedback.beginSession(generation)' \
  'progressFeedback.endSession(previous)' \
  'recovery.beginSession()' \
  'recovery.endSession()' \
  'resetDecoder()'; do
  grep -Fq "$fact" "$session_lifecycle" || {
    printf 'android_receiver_session_lifecycle_fact_missing: %s\n' "$fact" >&2
    exit 1
  }
done
grep -Fq 'receiverRecovery.onFrame(frame, generation)' "$main_activity" || {
  printf 'android_receiver_recovery_owner_frame_missing\n' >&2
  exit 1
}
grep -Fq 'receiverRecovery.onDecoderReset(nextGeneration)' "$main_activity" || {
  printf 'android_receiver_recovery_owner_reset_missing\n' >&2
  exit 1
}
grep -Fq 'recovery.attach(' "$decoder_factory" || {
  printf 'android_receiver_recovery_decoder_attach_missing\n' >&2
  exit 1
}
grep -Fq 'fun onDecoderReset(generation: Long)' "$recovery_lifecycle" || {
  printf 'android_receiver_recovery_lifecycle_reset_missing\n' >&2
  exit 1
}
grep -Fq 'recoveryOwner.onDecoderSubmit(fact)' "$presented_owner" || {
  printf 'android_receiver_recovery_submit_owner_missing\n' >&2
  exit 1
}
if rg -n 'ReceiverRecoveryAnchor|receiverRecoveryAnchor|decoderRecoveryCallbacks' \
  "$ROOT/android/app/src/main/kotlin" "$ROOT/android/core-wire"; then
  printf 'android_receiver_recovery_old_authority_present\n' >&2
  exit 1
fi
if rg -n -F 'receiverProgress.presented' "$ROOT/android/app/src/main/kotlin"; then
  printf 'android_presented_fact_has_direct_product_callers\n' >&2
  exit 1
fi
printf 'ok: Android receiver progress is Rust-authoritative and Surface-evidenced\n'
