#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BRIDGE_DIR="$ROOT/harmony/entry/src/main/cpp"
FIXTURE_DIR="$ROOT/harmony/entry/src/test/cpp"
BUILD_DIR="$(mktemp -d "${TMPDIR:-/tmp}/sc-harmony-core-bridge.XXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT

retired_shadow_paths=(
  "$BRIDGE_DIR/SuperconnectCorePolicyBridge.cpp"
  "$BRIDGE_DIR/SuperconnectCoreBridge.cpp"
  "$BRIDGE_DIR/SuperconnectCoreBridge.h"
  "$FIXTURE_DIR/CorePolicySmokeFixture.cpp"
  "$FIXTURE_DIR/CorePolicySmokeFixture.h"
  "$FIXTURE_DIR/SuperconnectCoreBridgeTest.cpp"
  "$FIXTURE_DIR/SuperconnectCoreBridgeHeaderCompile.c"
)
for retired_path in "${retired_shadow_paths[@]}"; do
  if [[ -e "$retired_path" ]]; then
    printf 'harmony_retired_core_shadow_source_exists: %s\n' "$retired_path" >&2
    exit 1
  fi
  retired_name="${retired_path##*/}"
  if grep -Fq "$retired_name" "$BRIDGE_DIR/CMakeLists.txt"; then
    printf 'harmony_product_contains_retired_core_shadow_source: %s\n' "$retired_name" >&2
    exit 1
  fi
done
for forbidden_build_control in SC_CORE_AR_BIN SC_CORE_OBJDUMP_BIN SUPERCONNECT_OHOS_LLVM_BIN; do
  if grep -Fq "$forbidden_build_control" "$BRIDGE_DIR/CMakeLists.txt"; then
    printf 'harmony_product_injects_ambient_core_build_control: %s\n' \
      "$forbidden_build_control" >&2
    exit 1
  fi
done
for required_receipt_contract in \
  'set(SUPERCONNECT_CORE_ARCHIVE_MODE "build" CACHE STRING' \
  'if(SUPERCONNECT_CORE_ARCHIVE_MODE STREQUAL "build")' \
  'elseif(SUPERCONNECT_CORE_ARCHIVE_MODE STREQUAL "verified-prebuilt")' \
  'tools/core_ffi_receipt.py" verify' \
  '--receipt "${SUPERCONNECT_CORE_RECEIPT}"' \
  '--target "${SUPERCONNECT_CORE_TARGET}"' \
  '--profile "${SUPERCONNECT_CORE_PROFILE}"' \
  '--variant full'; do
  if ! grep -Fq -- "$required_receipt_contract" "$BRIDGE_DIR/CMakeLists.txt"; then
    printf 'harmony_prebuilt_core_receipt_contract_missing: %s\n' \
      "$required_receipt_contract" >&2
    exit 1
  fi
done
if grep -Fq 'verified-prebuilt' "$ROOT/harmony/entry/build-profile.json5"; then
  printf 'harmony_prebuilt_core_receipt_mode_enabled_by_default\n' >&2
  exit 1
fi

listener_owner="$ROOT/harmony/entry/src/main/ets/transport/TcpServerListenerOwner.ets"
receiver="$ROOT/harmony/entry/src/main/ets/services/connection/role/ReceiverConnection.ets"
input_driver="$ROOT/harmony/entry/src/main/ets/input/ReceiverInputOwnershipDriver.ets"
control_codec="$ROOT/harmony/entry/src/main/ets/services/connection/RecoveryAnchorTransaction.ets"
connection_manager="$ROOT/harmony/entry/src/main/ets/services/ConnectionManager.ets"
legacy_listener="$ROOT/harmony/entry/src/main/ets/services/connection/ListenerLifecycle.ets"
if [[ -e "$legacy_listener" ]]; then
  printf 'harmony_listener_legacy_policy_is_production: %s\n' "$legacy_listener" >&2
  exit 1
fi
for retired_oracle in \
  "$ROOT/harmony/entry/src/test/SessionAdmissionCompatibilityOracle.ets" \
  "$ROOT/harmony/entry/src/test/ListenerLifecycleCompatibilityOracle.ets" \
  "$ROOT/harmony/entry/src/test/WireCompatibilityOracle.ets" \
  "$ROOT/harmony/entry/src/test/WireCompatibilityOracleFixture.mjs" \
  "$ROOT/shared/lifecycle/check-session-admission-arkts.mjs"; do
  if [[ -e "$retired_oracle" ]]; then
    printf 'harmony_compatibility_oracle_retained: %s\n' "$retired_oracle" >&2
    exit 1
  fi
done
if rg -q '\b(SessionAdmissionCompatibilityOracle|ListenerLifecycleCompatibilityOracle|WireCompatibilityOracle|FrameDecoderCompatibilityOracle)\b' \
  "$ROOT/harmony/entry/src/test"; then
  printf 'harmony_compatibility_oracle_identifier_retained\n' >&2
  exit 1
fi
for forbidden in lanRetryTimer lanRetryAttempt desiredLanAddress wiredGeneration lanGeneration; do
  if grep -Fq "$forbidden" "$listener_owner"; then
    printf 'harmony_listener_native_policy_leak: %s\n' "$forbidden" >&2
    exit 1
  fi
done
if ! grep -Fq 'ReceiverListenerRuntime' "$receiver"; then
  printf 'harmony_listener_active_runtime_missing\n' >&2
  exit 1
fi
for required in CoreInputOwnershipRuntime CoreInputOwnershipEffectKind input_reset; do
  if ! grep -Fq "$required" "$input_driver" 2>/dev/null; then
    printf 'harmony_input_ownership_active_driver_missing: %s\n' "$required" >&2
    exit 1
  fi
done
for required in 'encodeInputReset(reason)' coreInputResetWireEncode coreInputResetWireDecode; do
  if ! grep -Fq "$required" "$receiver" "$control_codec"; then
    printf 'harmony_input_reset_canonical_wire_missing: %s\n' "$required" >&2
    exit 1
  fi
done
if grep -Fq '"type":"input_reset"' "$receiver" "$control_codec"; then
  printf 'harmony_input_reset_manual_wire_present\n' >&2
  exit 1
fi
if grep -Fq 'new FrameInputSender(engine.frameSink())' "$connection_manager"; then
  printf 'harmony_input_ownership_bypassed_by_connection_manager\n' >&2
  exit 1
fi


secure_runtime="$ROOT/harmony/entry/src/main/ets/session/CoreSecureConnectionRuntime.ets"
secure_driver="$ROOT/harmony/entry/src/main/ets/session/SessionHandshakeDriver.ets"
secure_session="$ROOT/harmony/entry/src/main/ets/session/Session.ets"
secure_napi="$BRIDGE_DIR/CoreSecureConnectionNapi.cpp"
for required in \
  coreSecureConnectionApplySession coreSecureConnectionObserveRecordVersion \
  coreSecureConnectionRecordMaterialPrepared coreSecureConnectionRecordsActivated \
  coreSecureConnectionSealFrame coreSecureConnectionPush coreSecureConnectionDrainEffects; do
  if ! grep -Fq "$required" "$secure_runtime" "$secure_napi"; then
    printf 'harmony_secure_connection_runtime_missing: %s\n' "$required" >&2
    exit 1
  fi
done
for required in CoreSecureConnectionEffectKind.PrepareRecordContext \
  CoreSecureConnectionEffectKind.ActivateRecords recordMaterial.prepare \
  runtime.observeRecordVersion advanceBuffered waitForIdle; do
  if ! grep -Fq "$required" "$secure_driver"; then
    printf 'harmony_secure_connection_driver_missing: %s\n' "$required" >&2
    exit 1
  fi
done
for required in handshake.pushBytes handshake.sealFrame \
  'await this.routeInbound(frames[0])' 'this.handshake.advanceBuffered()'; do
  if ! grep -Fq "$required" "$secure_session"; then
    printf 'harmony_secure_connection_session_route_missing: %s\n' "$required" >&2
    exit 1
  fi
done
for required in AwaitingAdvance MarkAwaitingAdvance ClearAwaitingAdvance; do
  if ! grep -Fq "$required" "$secure_napi"; then
    printf 'harmony_secure_connection_napi_barrier_missing: %s\n' "$required" >&2
    exit 1
  fi
done
if rg -q 'CoreRecordRuntime|private records:|this\.records\.|PreparedRecordActivation' \
  "$secure_driver" "$secure_session"; then
  printf 'harmony_platform_owned_record_composition_remains\n' >&2
  exit 1
fi
if grep -Fq 'CoreRecordNapi.cpp' "$BRIDGE_DIR/CMakeLists.txt" || \
   grep -Fq 'RegisterCoreRecordNapi' "$BRIDGE_DIR/napi_init.cpp"; then
  printf 'harmony_product_retains_direct_record_napi\n' >&2
  exit 1
fi

python3 - "$BRIDGE_DIR/video_decoder_pipeline.cpp" <<'PY'
import pathlib
import sys

source = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8")
output_fact = source.find("SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT")
render_call = source.find("const int32_t rendered = OH_VideoDecoder_RenderOutputBuffer")
success_gate = source.find("if (rendered == AV_ERR_OK", render_call)
render_fact = source.find("SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED", success_gate)
observation_end = source.find("EndObservation", render_fact)
if min(output_fact, render_call, success_gate, render_fact, observation_end) < 0 or not (
        output_fact < render_call < success_gate < render_fact < observation_end):
    raise SystemExit("harmony_receiver_progress_render_boundary_not_proven")
if "SC_RECEIVER_PROGRESS_EVENT_PRESENTED" in source:
    raise SystemExit("harmony_receiver_progress_fakes_presented")
PY

case "$(uname -s):$(uname -m)" in
  Darwin:arm64) core_target="aarch64-apple-darwin" ;;
  Darwin:x86_64) core_target="x86_64-apple-darwin" ;;
  Linux:x86_64) core_target="x86_64-unknown-linux-gnu" ;;
  *)
    printf 'harmony_core_bridge_unsupported_host: %s:%s\n' "$(uname -s)" "$(uname -m)" >&2
    exit 65
    ;;
esac

CXX_BIN="${CXX:-clang++}"
OUTPUT_ROOT="$BUILD_DIR/core-ffi"
SC_CORE_FFI_OUTPUT_ROOT="$OUTPUT_ROOT" \
SC_CORE_CARGO_TARGET_DIR="${SC_CORE_CARGO_TARGET_DIR:-$ROOT/.build/harmony-core-bridge-host-cargo}" \
  "$ROOT/tools/build-core-ffi.sh" --target "$core_target" --profile ffi-release

archive="$OUTPUT_ROOT/$core_target/ffi-release/libsuperconnect_core.a"
node "$ROOT/shared/lifecycle/generate-session-admission-cpp.mjs" \
  "$BUILD_DIR/SessionAdmissionVectors.generated.h"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BUILD_DIR" -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreAdmissionActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreAdmissionActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-admission-test"
admission_symbols="$(nm -g "$BUILD_DIR/harmony-active-admission-test")"
for symbol in sc_harmony_admission_active_marker_v1 sc_admission_new_v1 \
  sc_admission_apply_v1 sc_admission_snapshot_v1 sc_admission_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$admission_symbols"; then
    printf 'harmony_admission_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-admission-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreWireActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreWireActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-wire-test"
"$BUILD_DIR/harmony-active-wire-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreWireActiveBridge.cpp" \
  "$FIXTURE_DIR/SourceSessionEffectTraceTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-source-session-test"
"$BUILD_DIR/harmony-source-session-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreAuthActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreAuthActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-auth-test"
auth_symbols="$(nm -g "$BUILD_DIR/harmony-active-auth-test")"
for symbol in sc_harmony_auth_active_marker_v1 sc_auth_peer_id_validate_v1 \
  sc_auth_proof_create_v1 sc_auth_proof_verify_v1 sc_auth_p256_public_from_private_v1 \
  sc_auth_pair_key_derive_v1 sc_auth_pair_secret_seal_v1 sc_auth_pair_secret_open_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$auth_symbols"; then
    printf 'harmony_auth_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-auth-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreSessionActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreSessionActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-session-test"
session_symbols="$(nm -g "$BUILD_DIR/harmony-active-session-test")"
for symbol in sc_harmony_session_active_marker_v1 sc_session_new_v1 sc_session_apply_v1 \
  sc_session_snapshot_v1 sc_session_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$session_symbols"; then
    printf 'harmony_session_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-session-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreSecureConnectionActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreSecureConnectionActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-secure-connection-test"
secure_connection_symbols="$(nm -g "$BUILD_DIR/harmony-active-secure-connection-test")"
for symbol in sc_harmony_secure_connection_active_marker_v1 sc_secure_connection_new_v1 \
  sc_secure_connection_apply_session_v1 sc_secure_connection_pop_effect_v1 \
  sc_secure_connection_snapshot_v1 sc_secure_connection_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$secure_connection_symbols"; then
    printf 'harmony_secure_connection_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-secure-connection-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreInputOwnershipActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreInputOwnershipActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-input-ownership-test"
input_ownership_symbols="$(nm -g "$BUILD_DIR/harmony-active-input-ownership-test")"
for symbol in sc_harmony_input_ownership_active_marker_v1 sc_input_ownership_new_v1 \
  sc_input_ownership_apply_v1 sc_input_ownership_snapshot_v1 \
  sc_input_ownership_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$input_ownership_symbols"; then
    printf 'harmony_input_ownership_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-input-ownership-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreCapabilityActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreCapabilityActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-capability-test"
capability_symbols="$(nm -g "$BUILD_DIR/harmony-active-capability-test")"
for symbol in sc_harmony_capability_active_marker_v1 sc_capability_negotiation_new_v1 \
  sc_capability_negotiation_apply_v1 sc_capability_negotiation_snapshot_v1 \
  sc_capability_negotiation_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$capability_symbols"; then
    printf 'harmony_capability_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-capability-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreCapabilityIntentV2ActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreCapabilityIntentV2ActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-capability-intent-v2-active-test"
intent_v2_symbols="$(nm -g "$BUILD_DIR/harmony-capability-intent-v2-active-test")"
for symbol in sc_harmony_capability_intent_v2_active_marker_v2 \
  sc_capability_intent_negotiation_new_v2 sc_capability_intent_negotiation_apply_v2 \
  sc_capability_intent_negotiation_snapshot_v2 sc_capability_intent_negotiation_free_v2; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$intent_v2_symbols"; then
    printf 'harmony_capability_intent_v2_active_missing_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-capability-intent-v2-active-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreListenerActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreListenerActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-listener-test"
listener_symbols="$(nm -g "$BUILD_DIR/harmony-active-listener-test")"
for symbol in sc_harmony_listener_active_marker_v1 sc_listener_lifecycle_new_v1 \
  sc_listener_lifecycle_apply_v1 sc_listener_lifecycle_snapshot_v1 \
  sc_listener_lifecycle_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$listener_symbols"; then
    printf 'harmony_listener_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-listener-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreReceiverPresentationActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreReceiverPresentationActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-receiver-presentation-test"
presentation_symbols="$(nm -g "$BUILD_DIR/harmony-active-receiver-presentation-test")"
for symbol in sc_harmony_receiver_presentation_active_marker_v1 \
  sc_receiver_presentation_new_v1 sc_receiver_presentation_apply_v1 \
  sc_receiver_presentation_snapshot_v1 sc_receiver_presentation_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$presentation_symbols"; then
    printf 'harmony_receiver_presentation_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-receiver-presentation-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreReceiverProgressActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreReceiverProgressActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-receiver-progress-test"
progress_symbols="$(nm -g "$BUILD_DIR/harmony-active-receiver-progress-test")"
for symbol in sc_harmony_receiver_progress_active_marker_v1 sc_receiver_progress_new_v1 \
  sc_receiver_progress_apply_v1 sc_receiver_progress_snapshot_v1 \
  sc_receiver_progress_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$progress_symbols"; then
    printf 'harmony_receiver_progress_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-receiver-progress-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreMediaRecoveryActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreMediaRecoveryActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-media-recovery-test"
recovery_symbols="$(nm -g "$BUILD_DIR/harmony-active-media-recovery-test")"
for symbol in sc_harmony_media_recovery_active_marker_v1 sc_media_recovery_new_v1 \
  sc_media_recovery_apply_v1 sc_media_recovery_free_v1; do
  if ! grep -Eq "[[:space:]]_?${symbol}$" <<<"$recovery_symbols"; then
    printf 'harmony_media_recovery_bridge_missing_linked_symbol: %s\n' "$symbol" >&2
    exit 1
  fi
done
"$BUILD_DIR/harmony-active-media-recovery-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" -I"$ROOT/core/include" \
  "$BRIDGE_DIR/CoreConnectionRecoveryActiveBridge.cpp" \
  "$FIXTURE_DIR/CoreConnectionRecoveryActiveBridgeTest.cpp" \
  "$archive" -o "$BUILD_DIR/harmony-active-connection-recovery-test"
"$BUILD_DIR/harmony-active-connection-recovery-test"

node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/ListenerLifecycleRecordFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/ReceiverProgressFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/shared/lifecycle/check-recovery-anchor-arkts.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/shared/lifecycle/check-core-listener-runtime-arkts.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/InputOwnershipRuntimeFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/MotionCoalescerFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/FinalAckWriteCompletionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SessionArtifactOwnerFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SessionSensitiveWireZeroizeFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/CoalescedIngressFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonySecretLifecycleFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyPairingTransactionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/HarmonyUiApi18Fixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/ExperienceCopyFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/ProductExperienceFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SessionTeardownFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/FullscreenNotificationFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/TcpPeerAuthenticationFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/UdpVideoWorkerOutboundFixture.mjs"
"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror -pthread \
  -I"$BRIDGE_DIR" "$FIXTURE_DIR/SourceCapturePipelineTest.cpp" \
  -o "$BUILD_DIR/source-capture-pipeline-test"
"$BUILD_DIR/source-capture-pipeline-test"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceCaptureNapiFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceCredentialStoreFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourcePeerCompatibilityFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceSessionAuthDirectionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceSessionCompositionFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceMediaRecoveryFlowFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceSessionAsyncSealRaceFixture.mjs"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/SourceMediaWriterBoundedFixture.mjs"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" \
  "$FIXTURE_DIR/VideoSubmissionAdmissionTest.cpp" \
  -o "$BUILD_DIR/video-submission-admission-test"
"$BUILD_DIR/video-submission-admission-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror -DSUPERCONNECT_TESTING \
  -I"$BRIDGE_DIR" \
  "$FIXTURE_DIR/DecoderEventGenerationTest.cpp" \
  -o "$BUILD_DIR/decoder-event-generation-test"
"$BUILD_DIR/decoder-event-generation-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" \
  "$FIXTURE_DIR/DecoderFatalLifecycleTest.cpp" \
  -o "$BUILD_DIR/decoder-fatal-lifecycle-test"
"$BUILD_DIR/decoder-fatal-lifecycle-test"

"$CXX_BIN" -std=c++17 -Wall -Wextra -Werror \
  -I"$BRIDGE_DIR" \
  "$FIXTURE_DIR/DecoderProgressTest.cpp" \
  -o "$BUILD_DIR/decoder-progress-test"
"$BUILD_DIR/decoder-progress-test"
node --experimental-transform-types --no-warnings \
  "$ROOT/harmony/entry/src/test/CapabilityIntentV2ActiveResponderFixture.mjs"
printf 'PASS: Harmony active production bridges and host contracts\n'
