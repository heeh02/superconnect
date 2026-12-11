#!/bin/zsh
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-android-product-compositions.sh"
source "$ROOT/tools/android-recovery-composition-contract.zsh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-standard-fixture.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

DEX_TOKENS=(
  WireNative nativeEncodeFrame nativeDecoderPush nativeEncodeInput nativeDecodeInput
  nativeEncodeVideoMeta nativeDecodeVideoMeta AuthNative nativeValidatePeerId nativeCreateProof
  nativeVerifyProof nativePublicFromPrivate nativeDerivePairKey nativeSealPairSecret nativeOpenPairSecret
  AdmissionNative SessionNative SessionReducer nativeSecureAbiVersion nativeObserveRecordVersion
  'Lcom/superconnect/receiver/CommercialGrantNative;'
  CommercialAccessGate nativeVerify CommercialVerifiedGrant
  nativeRecordMaterialPrepared nativeRecordsActivated nativeDrainEffects nativeSealFrame nativePush
  SecureRecordMaterialOwner SecureInboundFrame CapabilityNative CapabilityNegotiation
  CapabilityIntentV2Native CapabilityIntentV2Reducer nativeEncodeWire nativeDecodeWire
  nativeEncodeProfileWire nativeDecodeProfileWire SessionCapabilityDriver ListenerNative
  ListenerLifecycle ReceiverListenerRuntime ReceiverProgressNative ReceiverProgressRuntime
  nativeEncodeKeyframeRequest nativeDecodeKeyframeRequest VideoConfigWireNative
  nativeEncodeVideoConfig nativeDecodeVideoConfig
  ReceiverProgressFeedbackPublisher ReceiverProgressFeedbackController ReceiverPresentationNative
  ReceiverPresentationRuntime AndroidReceiverPresentationOwner ReceiverPresentationFact
  ReceiverPresentationSnapshot receiverPresentationCopy InputOwnershipNative InputOwnershipRuntime
  nativeEncodeInputReset nativeDecodeInputReset
  SessionControlNative SessionHelloWireNative ControlEnvelopeNative \
  'Lcom/superconnect/receiver/ControlEnvelopeNative;' nativeEncode nativeDecode decodeRecord
  nativeEncodeText nativeEncodeError nativeEncodeSessionFatalError nativeEncodeUdpAux
  routeInput escapeGesture connectionLost TcpServerTransport VideoDecoder InputRouter
  ReceiverSessionInspectorView ReceiverSessionInspectorCopy CapabilityIntentV2WireMessage
  CapabilityIntentV2WireKind ProductCapabilityProfileV2 PeerCapabilityProfileV2
  CapabilityIntentProfileV2Axes CapabilityIntentProfileV2AxisContract
  sc_android_standard_composition_v1 sc_android_standard_source_workspace_v1
  sc_android_standard_source_session_v1
  sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct AndroidProductFeatures
  StandardLowLatencyDecoderPolicy StandardLocalInkFeedback InkOverlay StandardWorkspaceChrome
  StandardProjectionPermissionHandoff StandardSourceDashboardView StandardSourceWorkspaceState
  StandardSourceSessionNative StandardSourceSessionDriver StandardSourceCapabilityDriver StandardTcpDialTransport
  StandardSourceSecureIngress
  StandardMediaProjectionService StandardMediaProjectionEncoder StandardProjectionEncoderResources
  StandardProjectionEncoderGenerationOwner StandardProjectionEncoderCoordinator StandardProjectionEncoderTransitionOwner
  StandardEncoderOutputContract StandardSourceMediaWriter StandardSourceMediaLedger StandardSourceMediaLedgerNative
  StandardH264AccessUnitParser StandardProjectionResourceStack StandardSourceLifecycleNative StandardSourceLifecycleRuntime
  StandardSourceLifecyclePlatformDriver StandardSourceReceiverProgress StandardSourceReceiverProgressCodec
  StandardProjectionHandoff StandardProjectionTerminal StandardSourceStreamEpoch StandardSourceMediaContract
  StandardSourceSessionDeadlineOwner StandardSourceSessionDispatch AndroidStandardSourceAuthCrypto
  AndroidDeviceEvidenceRuntime SuperconnectApplication sc-device-evidence-v2
  superconnect.android-app-transcript single-device-loopback ${SC_ANDROID_RECOVERY_DEX[@]}
)
NATIVE_TOKENS=(
  sc_android_core_abi_observe_fd_v1 sc_android_wire_active_marker_v1 sc_core_abi_version_v1
  sc_commercial_grant_verify_v1
  sc_core_abi_identity_v1 sc_frame_encode_v1 sc_frame_decoder_new_v1 sc_frame_decoder_push_v1
  sc_input_encode_v1 sc_input_decode_v1 sc_input_sequenced_encode_v1
  sc_input_sequenced_decode_v1 sc_video_meta_encode_v1 sc_video_meta_decode_v1
  sc_auth_peer_id_validate_v1 sc_auth_proof_create_v1 sc_auth_proof_verify_v1
  sc_auth_p256_public_from_private_v1 sc_auth_pair_key_derive_v1 sc_auth_pair_secret_seal_v1
  sc_auth_pair_secret_open_v1 sc_auth_wire_encode_v1 sc_auth_wire_decode_v1
  sc_admission_new_v1 sc_admission_apply_v1 sc_admission_snapshot_v1
  sc_admission_free_v1 sc_session_new_v1 sc_session_apply_v1 sc_session_snapshot_v1 sc_session_free_v1
  sc_secure_connection_new_v1 sc_secure_connection_free_v1
  sc_secure_connection_observe_record_version_v1 sc_secure_connection_apply_session_v1
  sc_secure_connection_record_material_prepared_v1 sc_secure_connection_records_activated_v1
  sc_secure_connection_pop_effect_v1 sc_secure_connection_snapshot_v1
  sc_secure_connection_seal_frame_v1 sc_secure_connection_push_v1
  sc_secure_connection_next_inbound_v1 sc_secure_connection_consume_inbound_v1
  sc_capability_negotiation_new_v1 sc_capability_negotiation_apply_v1 sc_capability_negotiation_free_v1
  sc_capability_intent_negotiation_new_v2 sc_capability_intent_negotiation_apply_v2
  sc_capability_intent_negotiation_snapshot_v2 sc_capability_intent_negotiation_free_v2
  sc_capability_intent_wire_encode_v2 sc_capability_intent_wire_decode_v2
  sc_capability_intent_profile_wire_encode_v2 sc_capability_intent_profile_wire_decode_v2
  sc_listener_lifecycle_new_v1 sc_listener_lifecycle_apply_v1 sc_listener_lifecycle_snapshot_v1
  sc_listener_lifecycle_free_v1 sc_receiver_progress_new_v1 sc_receiver_progress_apply_v1
  sc_receiver_progress_snapshot_v1 sc_receiver_progress_free_v1
  sc_receiver_progress_wire_encode_v1 sc_receiver_progress_wire_decode_v1
  sc_keyframe_request_wire_encode_v1 sc_keyframe_request_wire_decode_v1
  sc_video_config_wire_encode_v1 sc_video_config_wire_decode_v1
  sc_receiver_presentation_new_v1
  sc_receiver_presentation_apply_v1 sc_receiver_presentation_snapshot_v1
  sc_receiver_presentation_free_v1 sc_input_ownership_new_v1 sc_input_ownership_apply_v1
  sc_input_ownership_snapshot_v1 sc_input_ownership_free_v1
  sc_input_reset_wire_encode_v1 sc_input_reset_wire_decode_v1
  sc_session_control_wire_encode_v1 sc_session_control_wire_decode_v1
  sc_session_hello_wire_encode_v1 sc_session_hello_wire_decode_v1
  sc_control_envelope_claim_kind_v1 sc_control_envelope_decode_v1 sc_control_text_wire_encode_v1
  sc_control_error_wire_encode_v1 sc_control_session_fatal_error_wire_encode_v1
  sc_control_udp_aux_wire_encode_v1
  sc_capability_wire_encode_v1 sc_capability_wire_decode_v1
  Java_com_superconnect_receiver_AdmissionNative_nativeNew
  Java_com_superconnect_receiver_CommercialGrantNative_nativeVerify
  Java_com_superconnect_receiver_SessionNative_nativeNew
  Java_com_superconnect_receiver_SessionNative_nativeSecureAbiVersion
  Java_com_superconnect_receiver_SessionNative_nativeObserveRecordVersion
  Java_com_superconnect_receiver_SessionNative_nativeRecordMaterialPrepared
  Java_com_superconnect_receiver_SessionNative_nativeRecordsActivated
  Java_com_superconnect_receiver_SessionNative_nativeDrainEffects
  Java_com_superconnect_receiver_SessionNative_nativeSealFrame
  Java_com_superconnect_receiver_SessionNative_nativePush
  Java_com_superconnect_receiver_AuthWireNative_nativeEncodeWire
  Java_com_superconnect_receiver_AuthWireNative_nativeDecodeWire
  Java_com_superconnect_receiver_CapabilityNative_nativeNew
  Java_com_superconnect_receiver_CapabilityNative_nativeEncodeWire
  Java_com_superconnect_receiver_CapabilityNative_nativeDecodeWire
  Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeNew
  Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeEncodeWire
  Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeDecodeWire
  Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeEncodeProfileWire
  Java_com_superconnect_receiver_CapabilityIntentV2Native_nativeDecodeProfileWire
  Java_com_superconnect_receiver_ListenerNative_nativeNew
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeNew
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeWire
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeWire
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeKeyframeRequest
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeKeyframeRequest
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeVideoConfig
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeVideoConfig
  Java_com_superconnect_receiver_ReceiverPresentationNative_nativeNew
  Java_com_superconnect_receiver_InputOwnershipNative_nativeNew
  Java_com_superconnect_receiver_InputOwnershipNative_nativeEncodeInputReset
  Java_com_superconnect_receiver_InputOwnershipNative_nativeDecodeInputReset
  Java_com_superconnect_receiver_SessionControlNative_nativeEncode
  Java_com_superconnect_receiver_SessionControlNative_nativeDecode
  Java_com_superconnect_receiver_SessionHelloWireNative_nativeEncode
  Java_com_superconnect_receiver_SessionHelloWireNative_nativeDecode
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeDecode
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeText
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeError
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeSessionFatalError
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeUdpAux
  sc_android_standard_source_session_active_marker_v1
  Java_com_superconnect_receiver_StandardSourceSessionNative_nativeMarker
  sc_android_standard_source_media_ledger_active_marker_v1
  Java_com_superconnect_receiver_StandardSourceMediaLedgerNative_nativeNew
  sc_android_standard_source_lifecycle_active_marker_v1
  Java_com_superconnect_receiver_StandardSourceLifecycleNative_nativeNew
  sc_media_ledger_new_v1 sc_media_ledger_apply_v1 sc_media_ledger_snapshot_v1
  sc_media_ledger_pending_fact_v1 sc_media_ledger_dropped_for_v1 sc_media_ledger_free_v1
  sc_source_lifecycle_new_v1 sc_source_lifecycle_apply_v1 sc_source_lifecycle_accepts_callback_v1
  sc_source_lifecycle_snapshot_v1 sc_source_lifecycle_free_v1
  ${SC_ANDROID_RECOVERY_JNI[@]} ${SC_ANDROID_RECOVERY_RAW[@]}
)

make_apk() {
  local apk="$1" dex="$2" native="$3"
  local root="$TMP/root"
  rm -rf "$root"; mkdir -p "$root/lib/arm64-v8a"
  cp "$dex" "$root/classes.dex"
  cp "$native" "$root/lib/arm64-v8a/libsuperconnect_wire.so"
  (cd "$root" && zip -q -r "$apk" classes.dex lib)
}

make_multidex_apk() {
  local apk="$1" dex="$2" native="$3"
  local root="$TMP/root"
  rm -rf "$root"; mkdir -p "$root/lib/arm64-v8a"
  cp "$dex" "$root/classes.dex"
  print -- 'multi-dex-sentinel' > "$root/classes2.dex"
  cp "$native" "$root/lib/arm64-v8a/libsuperconnect_wire.so"
  (cd "$root" && zip -q -r "$apk" classes.dex classes2.dex lib)
}

make_long_tail_apk() {
  local apk="$1" dex="$2" native="$3" index
  local root="$TMP/root"
  local filler='xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx'
  rm -rf "$root"; mkdir -p "$root/lib/arm64-v8a" "$root/zz-long-tail"
  cp "$dex" "$root/classes.dex"
  cp "$native" "$root/lib/arm64-v8a/libsuperconnect_wire.so"
  for index in {1..512}; do
    : > "$root/zz-long-tail/${index}-${filler}"
  done
  (cd "$root" && zip -q -r "$apk" classes.dex lib zz-long-tail)
}

expect_failure() {
  local diagnostic="$1"; shift
  local output rc=0
  output="$(SC_ANDROID_NATIVE_FIXTURE=1 "$@" 2>&1)" || rc=$?
  [[ "$rc" -ne 0 && "$output" == *"$diagnostic"* ]] || {
    print -u2 -- "android_standard_fixture_false_green: $diagnostic"; return 1
  }
}

print -l -- ${DEX_TOKENS[@]} > "$TMP/good.dex"
print -l -- ${NATIVE_TOKENS[@]} > "$TMP/good.native"
make_apk "$TMP/good.apk" "$TMP/good.dex" "$TMP/good.native"
SC_ANDROID_NATIVE_FIXTURE=1 "$CHECKER" "$TMP/good.apk"
make_multidex_apk "$TMP/good-multidex.apk" "$TMP/good.dex" "$TMP/good.native"
SC_ANDROID_NATIVE_FIXTURE=1 "$CHECKER" "$TMP/good-multidex.apk"
make_long_tail_apk "$TMP/good-long-tail.apk" "$TMP/good.dex" "$TMP/good.native"
SC_ANDROID_NATIVE_FIXTURE=1 "$CHECKER" "$TMP/good-long-tail.apk"

for token in sc_android_standard_composition_v1 sc_android_standard_source_session_v1 \
  CapabilityIntentV2Native 'Lcom/superconnect/receiver/CommercialGrantNative;' \
  CommercialAccessGate nativeVerify \
  CommercialVerifiedGrant StandardMediaProjectionService StandardSourceConnectionRecoveryRuntime \
  SecureRecordMaterialOwner StandardSourceSecureIngress nativeSealFrame \
  'Lcom/superconnect/receiver/ControlEnvelopeNative;' \
  nativeDecode nativeEncodeText nativeEncodeError \
  nativeEncodeSessionFatalError nativeEncodeUdpAux; do
  grep -Fxv "$token" "$TMP/good.dex" > "$TMP/bad.dex"
  make_apk "$TMP/bad.apk" "$TMP/bad.dex" "$TMP/good.native"
  expect_failure "android_standard_missing_dex_contract: $token" "$CHECKER" "$TMP/bad.apk"
done
for token in 'Lcom/superconnect/receiver/ControlEnvelopeNative;' nativeDecode nativeEncodeText nativeEncodeError \
  nativeEncodeSessionFatalError nativeEncodeUdpAux; do
  sed "s|^${token}$|${token}Spoof|" "$TMP/good.dex" > "$TMP/bad.dex"
  make_apk "$TMP/bad.apk" "$TMP/bad.dex" "$TMP/good.native"
  expect_failure "android_standard_missing_dex_contract: $token" "$CHECKER" "$TMP/bad.apk"
done
for token in 'Lcom/superconnect/receiver/CommercialGrantNative;' nativeVerify; do
  sed "s|^${token}$|${token}Spoof|" "$TMP/good.dex" > "$TMP/bad.dex"
  make_apk "$TMP/bad.apk" "$TMP/bad.dex" "$TMP/good.native"
  expect_failure "android_standard_missing_dex_contract: $token" "$CHECKER" "$TMP/bad.apk"
done
for token in sc_frame_encode_v1 sc_capability_intent_wire_encode_v2 \
  sc_commercial_grant_verify_v1 \
  sc_secure_connection_seal_frame_v1 sc_secure_connection_push_v1 \
  sc_receiver_progress_wire_encode_v1 \
  sc_keyframe_request_wire_encode_v1 \
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeEncodeKeyframeRequest \
  Java_com_superconnect_receiver_ReceiverProgressNative_nativeDecodeWire \
  sc_input_reset_wire_encode_v1 \
  sc_session_control_wire_encode_v1 \
  sc_session_hello_wire_encode_v1 \
  Java_com_superconnect_receiver_SessionControlNative_nativeEncode \
  Java_com_superconnect_receiver_SessionHelloWireNative_nativeEncode \
  Java_com_superconnect_receiver_InputOwnershipNative_nativeEncodeInputReset \
  sc_control_envelope_claim_kind_v1 sc_control_envelope_decode_v1 sc_control_text_wire_encode_v1 \
  sc_control_error_wire_encode_v1 sc_control_session_fatal_error_wire_encode_v1 \
  sc_control_udp_aux_wire_encode_v1 \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeDecode \
  Java_com_superconnect_receiver_CommercialGrantNative_nativeVerify \
  Java_com_superconnect_receiver_SessionNative_nativeSealFrame \
  Java_com_superconnect_receiver_SessionNative_nativePush \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeText \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeError \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeSessionFatalError \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeUdpAux \
  sc_android_standard_source_session_active_marker_v1 \
  sc_android_standard_connection_recovery_active_marker_v1; do
  grep -Fxv "$token" "$TMP/good.native" > "$TMP/bad.native"
  make_apk "$TMP/bad.apk" "$TMP/good.dex" "$TMP/bad.native"
  expect_failure "android_standard_missing_native_contract: $token" "$CHECKER" "$TMP/bad.apk"
done
for token in sc_control_envelope_claim_kind_v1 sc_control_envelope_decode_v1 sc_control_text_wire_encode_v1 \
  sc_control_error_wire_encode_v1 sc_control_session_fatal_error_wire_encode_v1 \
  sc_control_udp_aux_wire_encode_v1 \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeDecode \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeText \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeError \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeSessionFatalError \
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeUdpAux; do
  sed "s/^${token}$/${token}_spoof/" "$TMP/good.native" > "$TMP/bad.native"
  make_apk "$TMP/bad.apk" "$TMP/good.dex" "$TMP/bad.native"
  expect_failure "android_standard_missing_native_contract: $token" "$CHECKER" "$TMP/bad.apk"
done
{ cat "$TMP/good.native"; print -- \
  'Java_com_superconnect_receiver_ControlEnvelopeNative_nativeParallelCodec'; } > "$TMP/bad.native"
make_apk "$TMP/bad.apk" "$TMP/good.dex" "$TMP/bad.native"
expect_failure android_standard_invalid_control_jni_surface "$CHECKER" "$TMP/bad.apk"
for retired in sc_android_free_composition_v1 sc_android_vip_composition_v1; do
  { cat "$TMP/good.dex"; print -- "$retired"; } > "$TMP/bad.dex"
  make_apk "$TMP/bad.apk" "$TMP/bad.dex" "$TMP/good.native"
  expect_failure "android_standard_contains_retired_authority: $retired" "$CHECKER" "$TMP/bad.apk"
done
{ cat "$TMP/good.dex"; print -- 'RenamedVipSourceFallback'; } > "$TMP/bad.dex"
make_apk "$TMP/bad.apk" "$TMP/bad.dex" "$TMP/good.native"
expect_failure android_standard_contains_retired_tier_name "$CHECKER" "$TMP/bad.apk"
{ cat "$TMP/good.native"; print -- 'Java_com_superconnect_receiver_VipRenamedFallback'; } \
  > "$TMP/bad.native"
make_apk "$TMP/bad.apk" "$TMP/good.dex" "$TMP/bad.native"
expect_failure android_standard_native_contains_retired_tier_name "$CHECKER" "$TMP/bad.apk"
rm -rf "$TMP/no-native"; mkdir -p "$TMP/no-native"; cp "$TMP/good.dex" "$TMP/no-native/classes.dex"
(cd "$TMP/no-native" && zip -q "$TMP/no-native.apk" classes.dex)
expect_failure android_standard_missing_native_library "$CHECKER" "$TMP/no-native.apk"

print -- 'ok: Android Standard artifact gate rejects missing, retired-tier, and spoofed closures'
