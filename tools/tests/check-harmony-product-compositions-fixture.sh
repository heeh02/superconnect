#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-harmony-product-compositions.sh"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-harmony-standard.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

for root in harmony/entry/src/free harmony/entry/src/vip; do
  [[ ! -e "$ROOT/$root" ]] || {
    print -u2 -- "harmony_standard_retired_source_root_present: $root"; exit 1
  }
done
for token in '"sourceRoots": ["./src/standard"]' \
  '"artifactName": "superconnect-standard"' \
  './src/standard/ets/workers/UdpVideoWorker.ets'; do
  grep -Fq -- "$token" "$ROOT/harmony/entry/build-profile.json5" || {
    print -u2 -- "harmony_standard_build_profile_missing: $token"; exit 1
  }
done
for retired in './src/free' './src/vip' 'superconnect-tablet-free' 'superconnect-tablet-vip'; do
  if grep -Fq -- "$retired" "$ROOT/harmony/entry/build-profile.json5"; then
    print -u2 -- "harmony_standard_build_profile_retains_edition: $retired"; exit 1
  fi
done

for symbol in sc_core_abi_identity_v1 sc_input_sequenced_encode_v1 \
  sc_input_sequenced_decode_v1 sc_video_meta_encode_v1 \
  sc_capability_intent_wire_encode_v2 sc_capability_intent_wire_decode_v2 \
  sc_capability_intent_profile_wire_encode_v2 sc_capability_intent_profile_wire_decode_v2 \
  sc_harmony_secure_connection_active_marker_v1 sc_secure_connection_new_v1 \
  sc_secure_connection_free_v1 sc_secure_connection_observe_record_version_v1 \
  sc_secure_connection_apply_session_v1 sc_secure_connection_record_material_prepared_v1 \
  sc_secure_connection_records_activated_v1 sc_secure_connection_pop_effect_v1 \
  sc_secure_connection_snapshot_v1 sc_secure_connection_seal_frame_v1 \
  sc_secure_connection_push_v1 sc_secure_connection_next_inbound_v1 \
  sc_secure_connection_consume_inbound_v1 sc_commercial_grant_verify_v1; do
  grep -Fq -- "LINKER:--undefined=$symbol" \
    "$ROOT/harmony/entry/src/main/cpp/CMakeLists.txt" || {
      print -u2 -- "harmony_product_missing_canonical_link_root: $symbol"; exit 1
    }
done

make_hap() {
  local output="$1" module_text="$2" native_text="${3:-}" shared="${4:-}"
  local stage="$WORK/stage-${output:t:r}"
  mkdir -p "$stage/ets" "$stage/libs/arm64-v8a"
  print -rn -- "$module_text" > "$stage/ets/modules.abc"
  if [[ -n "$native_text" ]]; then
    print -r -- "$native_text" > "$stage/libs/arm64-v8a/libsuperconnect.so"
    if [[ -n "$shared" ]]; then
      print -r -- shared > "$stage/libs/arm64-v8a/libc++_shared.so"
      (cd "$stage" && zip -q "$output" ets/modules.abc \
        libs/arm64-v8a/libsuperconnect.so libs/arm64-v8a/libc++_shared.so)
    else
      (cd "$stage" && zip -q "$output" ets/modules.abc libs/arm64-v8a/libsuperconnect.so)
    fi
  else
    (cd "$stage" && zip -q "$output" ets/modules.abc)
  fi
}

make_long_tail_hap() {
  local output="$1" module_text="$2" native_text="$3" shared="${4:-}" index
  local stage="$WORK/stage-long-tail-${output:t:r}"
  local filler='xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'
  mkdir -p "$stage/ets" "$stage/libs/arm64-v8a" "$stage/zz-long-tail"
  print -rn -- "$module_text" > "$stage/ets/modules.abc"
  print -r -- "$native_text" > "$stage/libs/arm64-v8a/libsuperconnect.so"
  [[ -z "$shared" ]] || print -r -- shared > "$stage/libs/arm64-v8a/libc++_shared.so"
  for index in {1..512}; do
    : > "$stage/zz-long-tail/${index}-${filler}"
  done
  (cd "$stage" && zip -q -r "$output" ets libs zz-long-tail)
}

expect_failure() {
  local expected="$1"; shift
  if "$@" >"$WORK/failure.log" 2>&1; then
    print -u2 -- "fixture expected failure: $expected"; exit 1
  fi
  grep -Fq -- "$expected" "$WORK/failure.log" || {
    print -u2 -- "fixture missing diagnostic: $expected"
    sed -n '1,100p' "$WORK/failure.log" >&2; exit 1
  }
}

replace_exact_line() {
  local input="$1" old="$2" new="$3" line
  while IFS= read -r line; do
    [[ "$line" == "$old" ]] && print -r -- "$new" || print -r -- "$line"
  done <<< "$input"
}

FAKE_NM="$WORK/llvm-nm"
print -r -- '#!/bin/sh
for argument do library="$argument"; done
while IFS= read -r symbol; do printf "00000000 T %s\n" "$symbol"; done < "$library"' > "$FAKE_NM"
chmod +x "$FAKE_NM"
export SC_HARMONY_NM="$FAKE_NM"
FAKE_READELF="$WORK/llvm-readelf"
print -r -- '#!/bin/sh
for argument do library="$argument"; done
grep -Fq NEEDS_SHARED_STL "$library" && printf " (NEEDED) Shared library: [libc++_shared.so]\n"
printf " (NEEDED) Shared library: [libnative_avscreen_capture.so]\n"
printf " (NEEDED) Shared library: [libnative_buffer.so]\n"
printf " (NEEDED) Shared library: [libnative_media_venc.so]\n"
exit 0' > "$FAKE_READELF"
chmod +x "$FAKE_READELF"
export SC_HARMONY_READELF="$FAKE_READELF"

ACTIVE_CALLS='coreWireAbiVersion coreEncodeFrame coreFrameDecoderNew coreFrameDecoderPush
coreEncodeInput coreEncodeVideoMeta coreParseVideoMeta coreAdmissionNew coreAdmissionApply coreAdmissionSnapshot
coreAdmissionFree coreAuthAbiVersion coreAuthValidatePeerId coreAuthCreateProof coreAuthVerifyProof
coreAuthPublicKey coreAuthDerivePairKey coreAuthSealPairSecret coreAuthOpenPairSecret
coreAuthWireEncode coreAuthWireDecode
coreSessionAbiVersion coreSessionNew coreSessionApply coreSessionSnapshot coreSessionFree
coreSecureConnectionAbiVersion coreSecureConnectionNew coreSecureConnectionApplySession
coreSecureConnectionObserveRecordVersion coreSecureConnectionRecordMaterialPrepared
coreSecureConnectionRecordsActivated coreSecureConnectionSnapshot coreSecureConnectionSealFrame
coreSecureConnectionSealVideoAsync coreSecureConnectionPush coreSecureConnectionDrainEffects
coreSecureConnectionFree
coreInputOwnershipAbiVersion coreInputOwnershipNew coreInputOwnershipApply
coreInputOwnershipSnapshot coreInputOwnershipFree coreInputResetWireEncode
coreInputResetWireDecode coreCapabilityAbiVersion coreCapabilityNew
coreSessionControlWireEncode coreSessionControlWireDecode
coreSessionHelloWireEncode coreSessionHelloWireDecode
coreControlEnvelopeDecode coreControlCapsUpdateEncode
coreControlTextEncode coreControlErrorEncode
coreControlSessionFatalErrorEncode coreControlUdpAuxEncode coreControlAuxAnchorAcceptedEncode
coreCapabilityApply coreCapabilitySnapshot coreCapabilityFree coreCapabilityWireEncode
coreCapabilityWireDecode coreCapabilityIntentV2New
coreCapabilityIntentV2Apply coreCapabilityIntentV2Snapshot coreCapabilityIntentV2Free
coreListenerAbiVersion coreListenerNew coreListenerApply coreListenerSnapshot coreListenerFree
coreReceiverPresentationAbiVersion coreReceiverPresentationNew coreReceiverPresentationApply
coreReceiverPresentationSnapshot coreReceiverPresentationFree coreReceiverProgressAbiVersion
coreReceiverProgressNowUs coreReceiverProgressBegin coreReceiverProgressApply
coreReceiverProgressSnapshot coreReceiverProgressWireEncode coreReceiverProgressWireDecode
coreMediaRecoveryWireEncode coreMediaRecoveryWireDecode
coreKeyframeRequestWireEncode coreKeyframeRequestWireDecode
coreVideoConfigWireEncode coreVideoConfigWireDecode
coreInputResetWireEncode coreInputResetWireDecode
coreSessionControlWireEncode coreSessionControlWireDecode
coreReceiverProgressClose coreReceiverProgressWatchFrame
setReceiverProgressStageCallback coreMediaRecoveryAbiVersion coreCapabilityIntentV2AbiVersion
coreCapabilityIntentV2WireEncode coreCapabilityIntentV2WireDecode
coreCapabilityIntentV2ProfileWireEncode coreCapabilityIntentV2ProfileWireDecode
commercialVerifierAvailable commercialGrantVerify CommercialGrantVerifier
HuksCommercialDeviceKey AssetCommercialGrantCache HarmonyCommercialAccessRuntime
CommercialDeviceProof CommercialLicenseServiceWire CommercialLicenseTransport
CommercialLicenseExchange CommercialAccessGate CommercialLockedView'
ACTIVE_CALLS="$ACTIVE_CALLS startSourceCapture stopSourceCapture"

TYPED_TEXT='CoreReceiverPresentationRuntime ListenerRebinding MediaAnchorDecoded MediaRecoveryStarted
InputRemote onBackPress RecoveryAnchorTracker anchor_output SessionCapabilityIntentV2Driver
ProductCapabilityProfileV2 PeerCapabilityProfileV2 capabilityIntentNegotiationVersion'
SECURE_OWNERS='CoreSecureConnectionRuntime SecureRecordMaterialOwner'
SOURCE_OWNERS='SourceConnectionOwner SourceCapabilityDriver SourceCredentialStore
SourceSessionHandshakeEffects SourceSharePanel SourceTcpSocketOwner SourceVideoWorkQueue'

ACTIVE_SYMBOLS='sc_harmony_core_abi_observe_fd_v1
sc_harmony_wire_active_marker_v1
sc_core_abi_version_v1
sc_core_abi_identity_v1
sc_frame_encode_v1
sc_frame_decoder_new_v1
sc_input_encode_v1
sc_input_decode_v1
sc_input_sequenced_encode_v1
sc_input_sequenced_decode_v1
sc_video_meta_encode_v1
sc_video_meta_decode_v1
sc_harmony_admission_active_marker_v1
sc_admission_new_v1
sc_admission_apply_v1
sc_admission_snapshot_v1
sc_admission_free_v1
sc_harmony_auth_active_marker_v1
sc_auth_peer_id_validate_v1
sc_auth_proof_create_v1
sc_auth_proof_verify_v1
sc_auth_p256_public_from_private_v1
sc_auth_pair_key_derive_v1
sc_auth_pair_secret_seal_v1
sc_auth_pair_secret_open_v1
sc_auth_wire_encode_v1
sc_auth_wire_decode_v1
sc_harmony_session_active_marker_v1
sc_session_new_v1
sc_session_apply_v1
sc_session_snapshot_v1
sc_session_free_v1
sc_harmony_secure_connection_active_marker_v1
sc_secure_connection_new_v1
sc_secure_connection_free_v1
sc_secure_connection_observe_record_version_v1
sc_secure_connection_apply_session_v1
sc_secure_connection_record_material_prepared_v1
sc_secure_connection_records_activated_v1
sc_secure_connection_pop_effect_v1
sc_secure_connection_snapshot_v1
sc_secure_connection_seal_frame_v1
sc_secure_connection_push_v1
sc_secure_connection_next_inbound_v1
sc_secure_connection_consume_inbound_v1
sc_commercial_grant_verify_v1
sc_harmony_input_ownership_active_marker_v1
sc_input_ownership_new_v1
sc_input_ownership_apply_v1
sc_input_ownership_snapshot_v1
sc_input_ownership_free_v1
sc_harmony_capability_active_marker_v1
sc_capability_negotiation_new_v1
sc_capability_negotiation_apply_v1
sc_capability_negotiation_snapshot_v1
sc_capability_negotiation_free_v1
sc_capability_wire_encode_v1
sc_capability_wire_decode_v1
sc_harmony_capability_intent_v2_active_marker_v2
sc_capability_intent_negotiation_new_v2
sc_capability_intent_negotiation_apply_v2
sc_capability_intent_negotiation_snapshot_v2
sc_capability_intent_negotiation_free_v2
sc_capability_intent_wire_encode_v2
sc_capability_intent_wire_decode_v2
sc_capability_intent_profile_wire_encode_v2
sc_capability_intent_profile_wire_decode_v2
sc_harmony_listener_active_marker_v1
sc_listener_lifecycle_new_v1
sc_listener_lifecycle_apply_v1
sc_listener_lifecycle_snapshot_v1
sc_listener_lifecycle_free_v1
sc_harmony_receiver_presentation_active_marker_v1
sc_receiver_presentation_new_v1
sc_receiver_presentation_apply_v1
sc_receiver_presentation_snapshot_v1
sc_receiver_presentation_free_v1
sc_harmony_receiver_progress_active_marker_v1
sc_receiver_progress_new_v1
sc_receiver_progress_apply_v1
sc_receiver_progress_snapshot_v1
sc_receiver_progress_free_v1
sc_receiver_progress_wire_encode_v1
sc_receiver_progress_wire_decode_v1
sc_media_recovery_wire_encode_v1
sc_media_recovery_wire_decode_v1
sc_keyframe_request_wire_encode_v1
sc_keyframe_request_wire_decode_v1
sc_video_config_wire_encode_v1
sc_video_config_wire_decode_v1
sc_input_reset_wire_encode_v1
sc_input_reset_wire_decode_v1
sc_session_control_wire_encode_v1
sc_session_control_wire_decode_v1
sc_session_hello_wire_encode_v1
sc_session_hello_wire_decode_v1
sc_control_envelope_decode_v1
sc_control_caps_update_wire_encode_v1
sc_control_text_wire_encode_v1
sc_control_error_wire_encode_v1
sc_control_session_fatal_error_wire_encode_v1
sc_control_udp_aux_wire_encode_v1
sc_control_aux_anchor_accepted_wire_encode_v1
sc_harmony_media_recovery_active_marker_v1
sc_media_recovery_new_v1
sc_media_recovery_apply_v1
sc_media_recovery_snapshot_v1
sc_media_recovery_free_v1
coreCapabilityIntentV2WireEncode
coreCapabilityIntentV2WireDecode
coreCapabilityIntentV2ProfileWireEncode
coreCapabilityIntentV2ProfileWireDecode
coreSecureConnectionAbiVersion
coreSecureConnectionNew
coreSecureConnectionApplySession
coreSecureConnectionObserveRecordVersion
coreSecureConnectionRecordMaterialPrepared
coreSecureConnectionRecordsActivated
coreSecureConnectionSnapshot
coreSecureConnectionSealFrame
coreSecureConnectionSealVideoAsync
coreSecureConnectionPush
coreSecureConnectionDrainEffects
coreSecureConnectionFree
coreVideoConfigWireEncode
coreVideoConfigWireDecode
coreControlEnvelopeDecode
coreControlCapsUpdateEncode
coreControlTextEncode
coreControlErrorEncode
coreControlSessionFatalErrorEncode
coreControlUdpAuxEncode
coreControlAuxAnchorAcceptedEncode
commercialGrantVerify
coreEncodeVideoMeta
startSourceCapture
stopSourceCapture'

BASE_MODULE="sc_harmony_standard_composition_v1
sc_harmony_authenticated_records_v1
TcpServerTransport
ReceiverProgress
WorkerUdpVideoReceiver
UdpVideoReceiver
UdpVideoWorker
$ACTIVE_CALLS
$TYPED_TEXT
$SECURE_OWNERS
$SOURCE_OWNERS"
GOOD="$WORK/standard-good.hap"
make_hap "$GOOD" "$BASE_MODULE" "$ACTIVE_SYMBOLS"

for call in ${=ACTIVE_CALLS}; do
  missing="$WORK/no-call-$call.hap" spoof="$WORK/spoof-call-$call.hap"
  make_hap "$missing" "${BASE_MODULE//$call/}" "$ACTIVE_SYMBOLS"
  make_hap "$spoof" "${BASE_MODULE//$call/${call}Spoof}" "$ACTIVE_SYMBOLS"
  diagnostic="harmony_product_missing_active_core_call: $call"
  expect_failure "$diagnostic" "$CHECKER" "$missing"
  expect_failure "$diagnostic" "$CHECKER" "$spoof"
done

for owner in ${=SECURE_OWNERS}; do
  missing="$WORK/no-owner-$owner.hap" spoof="$WORK/spoof-owner-$owner.hap"
  make_hap "$missing" "${BASE_MODULE//$owner/}" "$ACTIVE_SYMBOLS"
  make_hap "$spoof" "${BASE_MODULE//$owner/${owner}Spoof}" "$ACTIVE_SYMBOLS"
  expect_failure "harmony_product_missing_secure_connection_owner: $owner" "$CHECKER" "$missing"
  expect_failure "harmony_product_missing_secure_connection_owner: $owner" "$CHECKER" "$spoof"
done

for owner in ${=SOURCE_OWNERS}; do
  missing="$WORK/no-source-owner-$owner.hap" spoof="$WORK/spoof-source-owner-$owner.hap"
  make_hap "$missing" "${BASE_MODULE//$owner/}" "$ACTIVE_SYMBOLS"
  make_hap "$spoof" "${BASE_MODULE//$owner/${owner}Spoof}" "$ACTIVE_SYMBOLS"
  expect_failure "harmony_product_missing_source_owner: $owner" "$CHECKER" "$missing"
  expect_failure "harmony_product_missing_source_owner: $owner" "$CHECKER" "$spoof"
done

for symbol in ${(f)ACTIVE_SYMBOLS}; do
  missing="$WORK/no-symbol-${symbol}.hap" spoof="$WORK/spoof-symbol-${symbol}.hap"
  make_hap "$missing" "$BASE_MODULE" "${ACTIVE_SYMBOLS//$symbol/}"
  make_hap "$spoof" "$BASE_MODULE" "${ACTIVE_SYMBOLS//$symbol/${symbol}_spoof}"
  if [[ "$symbol" == coreCapabilityIntentV2* || "$symbol" == coreSecureConnection* || \
    "$symbol" == coreVideoConfig* || \
    "$symbol" == coreControl* || "$symbol" == coreEncodeVideoMeta || \
    "$symbol" == startSourceCapture || "$symbol" == stopSourceCapture || \
    "$symbol" == commercialGrantVerify ]]; then
    diagnostic="harmony_product_missing_native_descriptor: $symbol"
  else
    diagnostic="harmony_product_missing_active_core_symbol: $symbol"
  fi
  expect_failure "$diagnostic" "$CHECKER" "$missing"
  expect_failure "$diagnostic" "$CHECKER" "$spoof"
done

for mutation in \
  'sc_harmony_free_composition_v1|harmony_standard_contains_retired_edition' \
  'sc_harmony_vip_composition_v1|harmony_standard_contains_retired_edition' \
  'SessionAdmissionCompatibilityOracle|harmony_product_contains_legacy_admission_oracle' \
  'FrameDecoderCompatibilityOracle|harmony_product_contains_legacy_wire_oracle' \
  'AuthCryptoCompatibilityOracle|harmony_product_contains_legacy_auth_oracle' \
  'ReceiverPresentationCompatibilityOracle|harmony_product_contains_legacy_presentation_oracle' \
  'CapabilityIntentV2Shadow|harmony_product_contains_intent_v2_shadow' \
  'FlatIntentObjectParser|harmony_product_contains_legacy_intent_codec' \
  'HostConnection|harmony_product_contains_unsupported_source_stub'; do
  token="${mutation%%|*}" diagnostic="${mutation#*|}" hap="$WORK/mutation-${token}.hap"
  make_hap "$hap" "$BASE_MODULE $token" "$ACTIVE_SYMBOLS"
  expect_failure "$diagnostic" "$CHECKER" "$hap"
done

for capability in WorkerUdpVideoReceiver UdpVideoReceiver UdpVideoWorker TcpServerTransport; do
  hap="$WORK/no-capability-$capability.hap"
  mutated="$(replace_exact_line "$BASE_MODULE" "$capability" "${capability}Spoof")"
  make_hap "$hap" "$mutated" "$ACTIVE_SYMBOLS"
  expect_failure "harmony_standard_missing_product_capability: $capability" "$CHECKER" "$hap"
done

missing_marker="$WORK/no-standard-marker.hap"
make_hap "$missing_marker" "${BASE_MODULE//sc_harmony_standard_composition_v1/}" "$ACTIVE_SYMBOLS"
expect_failure 'harmony_standard_missing_product_marker' "$CHECKER" "$missing_marker"
missing_record_marker="$WORK/no-record-marker.hap"
make_hap "$missing_record_marker" "${BASE_MODULE//sc_harmony_authenticated_records_v1/}" "$ACTIVE_SYMBOLS"
expect_failure 'harmony_standard_missing_authenticated_record_marker' "$CHECKER" "$missing_record_marker"

duplicate_observer="$WORK/duplicate-observer.hap"
make_hap "$duplicate_observer" "$BASE_MODULE" "$ACTIVE_SYMBOLS
sc_harmony_core_abi_observe_fd_v1"
expect_failure 'harmony_product_invalid_core_abi_observer_surface:' "$CHECKER" "$duplicate_observer"

shared="$WORK/shared-stl.hap"
make_hap "$shared" "$BASE_MODULE" "$ACTIVE_SYMBOLS" shared
expect_failure 'harmony_product_contains_shared_stl' "$CHECKER" "$shared"

long_tail="$WORK/long-tail-good.hap"
make_long_tail_hap "$long_tail" "$BASE_MODULE" "$ACTIVE_SYMBOLS"
"$CHECKER" "$long_tail"
long_tail_shared="$WORK/long-tail-shared-stl.hap"
make_long_tail_hap "$long_tail_shared" "$BASE_MODULE" "$ACTIVE_SYMBOLS" shared
expect_failure 'harmony_product_contains_shared_stl' "$CHECKER" "$long_tail_shared"

runtime="$WORK/static-runtime.hap"
make_hap "$runtime" "$BASE_MODULE" "$ACTIVE_SYMBOLS
__cxa_throw"
expect_failure 'harmony_product_exports_static_stl_runtime: __cxa_throw' "$CHECKER" "$runtime"

"$CHECKER" "$GOOD"
print -- 'ok: Harmony standard product composition fixture'
