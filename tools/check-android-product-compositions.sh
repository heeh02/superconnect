#!/bin/zsh
set -euo pipefail
EXPECTED_PACKAGE=com.superconnect.receiver
EXPECTED_LABEL=Superconnect
PREVIEW=0
if [[ "${1:-}" == --standard-preview ]]; then
  PREVIEW=1
  EXPECTED_PACKAGE=com.superconnect.receiver.preview
  EXPECTED_LABEL="Superconnect Preview"
  shift
fi
if [[ "$#" -ne 1 ]]; then
  print -u2 -- 'usage: check-android-product-compositions.sh [--standard-preview] <standard.apk>'
  exit 64
fi
if (( PREVIEW )) && [[ -z "${SC_ANDROID_AAPT2:-}" || "${SC_ANDROID_NATIVE_FIXTURE:-0}" == 1 ]]; then
  print -u2 -- 'android_preview_requires_aapt2_and_real_native_artifact'
  exit 1
fi
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
source "$ROOT/tools/android-recovery-composition-contract.zsh"
source "$ROOT/tools/android-product-composition-helpers.zsh"
"$ROOT/tools/check-android-admission-boundary.sh"
"$ROOT/tools/check-android-wire-boundary.sh"
zsh "$ROOT/tools/check-android-manifest-flavors.sh"
APK="$1"
CHECK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-standard-check.XXXXXX")"
trap 'rm -rf "$CHECK_TMP"' EXIT

canonical_dex_entries() {
  local output
  output="$(python3 "$ROOT/tools/android_dex_inspection.py" list-dex "$1" 2>&1)" || {
    print -u2 -- "android_standard_invalid_dex_layout: $output"; return 1
  }
  print -r -- "$output"
}

artifact_strings() {
  [[ -f "$1" ]] || { print -u2 -- "android_standard_missing_apk: $1"; return 1; }
  if [[ "${SC_ANDROID_NATIVE_FIXTURE:-0}" == 1 ]]; then
    : > "$2"
    local entry
    for entry in "${(f)$(canonical_dex_entries "$1")}"; do
      unzip -p "$1" "$entry" | strings >> "$2"
    done
  else
    local sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
    local dexdump="${SC_ANDROID_DEXDUMP:-$sdk/build-tools/35.0.0/dexdump}"
    [[ -x "$dexdump" && ! -L "$dexdump" ]] || {
      print -u2 -- 'android_standard_missing_dexdump'; return 1
    }
    python3 "$ROOT/tools/android_dex_inspection.py" list-strings "$1" "$dexdump" > "$2"
  fi
  [[ -s "$2" ]] || { print -u2 -- "android_standard_empty_dex: $1"; return 1; }
}

native_symbols() {
  local entry='lib/arm64-v8a/libsuperconnect_wire.so'
  grep -Fqx "$entry" "$APK_ENTRIES" || {
    print -u2 -- "android_standard_missing_native_library: $1"; return 1
  }
  unzip -p "$1" "$entry" > "$3"
  [[ -s "$3" ]] || { print -u2 -- "android_standard_empty_native_library: $1"; return 1; }
  if [[ "${SC_ANDROID_NATIVE_FIXTURE:-0}" == 1 ]]; then
    strings "$3" > "$2"
    return
  fi
  local description nm_bin="${SC_ANDROID_NM:-}"
  description="$(file -b "$3")"
  [[ "$description" == *ELF* && "$description" == *ARM\ aarch64* ]] || {
    print -u2 -- "android_standard_wrong_native_arch: $description"; return 1
  }
  if [[ -z "$nm_bin" ]]; then
    local sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
    nm_bin="$(find "$sdk/ndk" -type f -path '*/toolchains/llvm/prebuilt/*/bin/llvm-nm' 2>/dev/null | sort -V | tail -1)"
  fi
  [[ -x "$nm_bin" ]] || { print -u2 -- 'android_standard_missing_llvm_nm'; return 1; }
  "$nm_bin" -D --defined-only "$3" > "$2"
}

DEX="$CHECK_TMP/standard.strings"
NATIVE="$CHECK_TMP/standard-native.symbols"
artifact_strings "$APK" "$DEX"
APK_ENTRIES="$CHECK_TMP/standard.entries"
if ! unzip -Z1 "$APK" > "$APK_ENTRIES" || [[ ! -s "$APK_ENTRIES" ]]; then
  print -u2 -- "android_standard_invalid_archive_index: $APK"; exit 1
fi
if grep -Eq '(^|/)libsuperconnect_core_shadow\.so$' "$APK_ENTRIES"; then
  print -u2 -- 'android_standard_contains_core_shadow_library'; exit 1
fi
native_symbols "$APK" "$NATIVE" "$CHECK_TMP/libsuperconnect_wire.so"

typeset -a common_dex=(
  WireNative nativeEncodeFrame nativeDecoderPush nativeEncodeInput nativeDecodeInput
  nativeEncodeVideoMeta nativeDecodeVideoMeta AuthNative nativeValidatePeerId nativeCreateProof
  nativeVerifyProof nativePublicFromPrivate nativeDerivePairKey nativeSealPairSecret
  nativeOpenPairSecret AdmissionNative SessionNative SessionReducer CapabilityNative
  nativeSecureAbiVersion nativeObserveRecordVersion nativeRecordMaterialPrepared
  nativeRecordsActivated nativeDrainEffects nativeSealFrame nativePush SecureRecordMaterialOwner
  SecureInboundFrame
  CapabilityNegotiation CapabilityIntentV2Native CapabilityIntentV2Reducer nativeEncodeWire
  nativeDecodeWire nativeEncodeProfileWire nativeDecodeProfileWire SessionCapabilityDriver
  ListenerNative ListenerLifecycle ReceiverListenerRuntime ReceiverProgressNative
  nativeEncodeKeyframeRequest nativeDecodeKeyframeRequest VideoConfigWireNative
  nativeEncodeVideoConfig nativeDecodeVideoConfig
  ReceiverProgressRuntime ReceiverProgressFeedbackPublisher ReceiverProgressFeedbackController
  ReceiverPresentationNative ReceiverPresentationRuntime AndroidReceiverPresentationOwner
  ReceiverPresentationFact ReceiverPresentationSnapshot receiverPresentationCopy
  InputOwnershipNative InputOwnershipRuntime nativeEncodeInputReset nativeDecodeInputReset
  SessionControlNative SessionHelloWireNative ControlEnvelopeNative nativeEncode nativeDecode decodeRecord
  nativeEncodeText nativeEncodeError nativeEncodeSessionFatalError nativeEncodeUdpAux
  routeInput escapeGesture connectionLost
  TcpServerTransport VideoDecoder InputRouter ReceiverSessionInspectorView ReceiverSessionInspectorCopy
  CapabilityIntentV2WireMessage CapabilityIntentV2WireKind ProductCapabilityProfileV2
  PeerCapabilityProfileV2 CapabilityIntentProfileV2Axes CapabilityIntentProfileV2AxisContract
)
typeset -a standard_dex=(
  sc_android_standard_composition_v1 sc_android_standard_source_workspace_v1
  sc_android_standard_source_session_v1
  sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct
  AndroidProductFeatures StandardLowLatencyDecoderPolicy StandardLocalInkFeedback InkOverlay StandardWorkspaceChrome
  StandardProjectionPermissionHandoff StandardSourceDashboardView StandardSourceWorkspaceState
  StandardSourceSessionNative StandardSourceSessionDriver StandardSourceCapabilityDriver StandardTcpDialTransport
  StandardSourceSecureIngress
  StandardMediaProjectionService StandardMediaProjectionEncoder StandardProjectionEncoderResources
  StandardProjectionEncoderGenerationOwner StandardProjectionEncoderCoordinator StandardProjectionEncoderTransitionOwner
  StandardEncoderOutputContract StandardSourceMediaWriter StandardSourceMediaLedger StandardSourceMediaLedgerNative
  StandardH264AccessUnitParser StandardProjectionResourceStack StandardSourceLifecycleNative
  StandardSourceLifecycleRuntime StandardSourceLifecyclePlatformDriver StandardSourceReceiverProgress
  StandardSourceReceiverProgressCodec StandardProjectionHandoff StandardProjectionTerminal StandardSourceStreamEpoch
  StandardSourceMediaContract StandardSourceSessionDeadlineOwner StandardSourceSessionDispatch
  AndroidStandardSourceAuthCrypto AndroidDeviceEvidenceRuntime SuperconnectApplication
  sc-device-evidence-v2 superconnect.android-app-transcript single-device-loopback
  ${SC_ANDROID_RECOVERY_DEX[@]}
)
for token in ${common_dex[@]} ${standard_dex[@]}; do
  require_text "$DEX" "$token" android_standard_missing_dex_contract
done
# CONTROL method names are intentionally short and overlap older JNI names. Require the exact
# Kotlin owner metadata path and exact method entries so suffixes cannot spoof the active object.
for token in 'Lcom/superconnect/receiver/ControlEnvelopeNative;' nativeDecode nativeEncodeText nativeEncodeError \
  nativeEncodeSessionFatalError nativeEncodeUdpAux; do
  grep -Fxq -- "$token" "$DEX" || {
    print -u2 -- "android_standard_missing_dex_contract: $token"; exit 1
  }
done
# Bind the pairing verifier to its exact owner. String literals and debug metadata are insufficient.
auth_descriptor='Lcom/superconnect/protocol/AuthNative;'
if [[ "${SC_ANDROID_NATIVE_FIXTURE:-0}" == 1 ]]; then
  for token in "$auth_descriptor" nativeVerifyProof; do
    grep -Fxq -- "$token" "$DEX" || {
      print -u2 -- "android_standard_missing_dex_contract: $token"; exit 1
    }
  done
else
  sdk="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
  dexdump="${SC_ANDROID_DEXDUMP:-$sdk/build-tools/35.0.0/dexdump}"
  [[ -x "$dexdump" && ! -L "$dexdump" ]] || {
    print -u2 -- 'android_standard_missing_dexdump'; exit 1
  }
  python3 "$ROOT/tools/android_dex_inspection.py" require-class-method \
    "$APK" "$dexdump" "$auth_descriptor" nativeVerifyProof || {
      print -u2 -- 'android_standard_missing_dex_contract: auth-native-owner'; exit 1
    }
fi
# Both DEX and native checks reject packaging an obsolete billing runtime.
for symbol in sc_commercial_ Java_com_superconnect_receiver_Commercial; do
  forbid_text "$NATIVE" "$symbol" android_standard_contains_billing_symbol
done
for retired in 'Lcom/huawei/hms/' 'Lcom/superconnect/receiver/Commercial' \
  'Lcom/superconnect/receiver/AndroidCommercial' sc_android_free_composition_v1 sc_android_vip_composition_v1 \
  SessionAdmissionCompatibilityOracle WireCompatibilityOracle AuthCompatibilityOracle \
  ListenerLifecycleCompatibilityOracle CapabilityIntentV2Shadow SuperconnectCoreShadow \
  CapabilityIntentV2WireCodec CapabilityIntentV2FlatObjectParser CapabilityIntentV2Scalar \
  CapabilityIntentProfileV2WireCodec ReceiverUiStatus ReceiverUiPhase LegacyReceiverUiStatus \
  'VIP · SOURCE WORKSPACE' 'VIP source' 'VIP recovery' 'VIP media' 'VIP native' \
  sc-vip-source vip-low-latency-hint superconnect_vip_projection 'Free DEX'; do
  forbid_text "$DEX" "$retired" android_standard_contains_retired_authority
done
if grep -Eq 'Vip|VIP|(^|[^[:alnum:]_])vip([^[:alnum:]_]|$)' "$DEX"; then
  print -u2 -- 'android_standard_contains_retired_tier_name'; exit 1
fi

typeset -a common_native=(
  sc_android_core_abi_observe_fd_v1 sc_android_wire_active_marker_v1
  sc_core_abi_version_v1 sc_core_abi_identity_v1 sc_frame_encode_v1 sc_frame_decoder_new_v1
  sc_frame_decoder_push_v1 sc_input_encode_v1 sc_input_decode_v1 sc_input_sequenced_encode_v1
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
  sc_session_control_wire_encode_v1 sc_session_control_wire_decode_v1
  sc_session_hello_wire_encode_v1 sc_session_hello_wire_decode_v1
  sc_control_envelope_claim_kind_v1 sc_control_envelope_decode_v1 sc_control_text_wire_encode_v1
  sc_control_error_wire_encode_v1 sc_control_session_fatal_error_wire_encode_v1
  sc_control_udp_aux_wire_encode_v1
  sc_capability_wire_encode_v1 sc_capability_wire_decode_v1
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
  sc_receiver_presentation_new_v1 sc_receiver_presentation_apply_v1
  sc_receiver_presentation_snapshot_v1 sc_receiver_presentation_free_v1
  sc_input_ownership_new_v1 sc_input_ownership_apply_v1 sc_input_ownership_snapshot_v1
  sc_input_ownership_free_v1 sc_input_reset_wire_encode_v1 sc_input_reset_wire_decode_v1
  Java_com_superconnect_receiver_AdmissionNative_nativeNew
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
)
typeset -a standard_native=(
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
require_exact_native_symbol_surface "$NATIVE" sc_android_core_abi_observe_fd_v1 sc_android_core_abi_observe
for token in ${common_native[@]} ${standard_native[@]}; do
  require_native_symbol "$NATIVE" "$token" android_standard_missing_native_contract
done
typeset -a control_jni_surface=(
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeDecode
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeText
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeError
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeSessionFatalError
  Java_com_superconnect_receiver_ControlEnvelopeNative_nativeEncodeUdpAux
)
print -l -- ${control_jni_surface[@]} | LC_ALL=C sort > "$CHECK_TMP/control-jni.expected"
/usr/bin/awk 'index($NF, "Java_com_superconnect_receiver_ControlEnvelopeNative_") == 1 { print $NF }' \
  "$NATIVE" | LC_ALL=C sort > "$CHECK_TMP/control-jni.actual"
cmp -s "$CHECK_TMP/control-jni.expected" "$CHECK_TMP/control-jni.actual" || {
  print -u2 -- 'android_standard_invalid_control_jni_surface'; exit 1
}
for retired in sc_core_test_panic_v1 sc_android_core_shadow_ Java_com_superconnect_core_shadow_ \
  sc_android_free_composition_v1 sc_android_vip_composition_v1; do
  forbid_text "$NATIVE" "$retired" android_standard_contains_retired_native_authority
done
if grep -Eq 'Vip|VIP|(^|[^[:alnum:]_])vip([^[:alnum:]_]|$)' "$NATIVE"; then
  print -u2 -- 'android_standard_native_contains_retired_tier_name'; exit 1
fi

if [[ -n "${SC_ANDROID_AAPT2:-}" ]]; then
  [[ -x "$SC_ANDROID_AAPT2" ]] || { print -u2 -- 'android_standard_invalid_aapt2'; exit 1; }
  DEXDUMP="${SC_ANDROID_DEXDUMP:-${SC_ANDROID_AAPT2:h}/dexdump}"
  [[ -x "$DEXDUMP" ]] || { print -u2 -- "android_standard_invalid_dexdump: $DEXDUMP"; exit 1; }
  python3 "$ROOT/tools/android_manifest_contract.py" merge \
    --main "$ROOT/android/app/src/main/AndroidManifest.xml" \
    --overlay "$ROOT/android/app/src/standard/AndroidManifest.xml" \
    --package "$EXPECTED_PACKAGE" --output "$CHECK_TMP/expected.xml"
  "$SC_ANDROID_AAPT2" dump packagename "$APK" > "$CHECK_TMP/package.txt"
  "$SC_ANDROID_AAPT2" dump xmltree "$APK" --file AndroidManifest.xml > "$CHECK_TMP/manifest.txt"
  "$SC_ANDROID_AAPT2" dump permissions "$APK" > "$CHECK_TMP/permissions.txt"
  : > "$CHECK_TMP/dexdump.txt"
  local_index=0
  for entry in "${(f)$(canonical_dex_entries "$APK")}"; do
    unzip -p "$APK" "$entry" > "$CHECK_TMP/classes-$local_index.dex"
    "$DEXDUMP" "$CHECK_TMP/classes-$local_index.dex" >> "$CHECK_TMP/dexdump.txt"
    local_index=$((local_index + 1))
  done
  python3 "$ROOT/tools/android_manifest_contract.py" verify-artifact \
    --expected "$CHECK_TMP/expected.xml" --packagename "$CHECK_TMP/package.txt" \
    --xmltree "$CHECK_TMP/manifest.txt" --permissions "$CHECK_TMP/permissions.txt" \
    --dexdump "$CHECK_TMP/dexdump.txt"
  if grep -Eq 'com[.]superconnect[.]purchase_channel|android.intent.category.BROWSABLE|com[.]huawei[.]hms' "$CHECK_TMP/manifest.txt"; then
    print -u2 -- 'android_standard_obsolete_manifest_route'; exit 1
  fi
  [[ "$($SC_ANDROID_AAPT2 dump packagename "$APK")" == "$EXPECTED_PACKAGE" ]] || {
    print -u2 -- 'android_standard_wrong_package'; exit 1
  }
  BADGING="$($SC_ANDROID_AAPT2 dump badging "$APK")"
  if (( PREVIEW )) && ! grep -Fqx 'application-debuggable' <<< "$BADGING"; then
    print -u2 -- 'android_preview_must_be_debuggable'; exit 1
  fi
  grep -Fqx "application-label:'$EXPECTED_LABEL'" <<< "$BADGING" || {
    print -u2 -- 'android_standard_wrong_label'; exit 1
  }
  for manifest_value in android.permission.FOREGROUND_SERVICE_MEDIA_PROJECTION \
    com.superconnect.receiver.StandardMediaProjectionService \
    com.superconnect.receiver.SuperconnectApplication; do
    grep -Fq "$manifest_value" "$CHECK_TMP/manifest.txt" || {
      print -u2 -- "android_standard_manifest_missing_source_runtime: $manifest_value"; exit 1
    }
  done
fi

print -- 'ok: Android Standard APK contains one Rust-backed receiver/source composition'
