#!/bin/zsh
set -euo pipefail

if [[ "$#" -ne 1 ]]; then
  print -u2 -- 'usage: check-harmony-product-compositions.sh <standard.hap>'
  exit 64
fi

STANDARD_HAP="$1"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CHECK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-harmony-product-check.XXXXXX")"
trap 'rm -rf "$CHECK_TMP"' EXIT

python3 - "$ROOT/harmony/entry/src/main/resources/base/profile/backup_config.json" <<'PY'
import json, sys
with open(sys.argv[1], encoding="utf-8") as source:
    value = json.load(source)
if value != {"allowToBackupRestore": False}:
    raise SystemExit("harmony_standard_pairing_state_backup_must_be_disabled")
PY

python3 - "$ROOT/harmony/entry/src/main/module.json5" <<'PY'
import re, sys
source = open(sys.argv[1], encoding="utf-8").read()
blocks = re.findall(r'"deviceTypes"\s*:\s*\[([^]]*)\]', source)
if len(blocks) != 1 or re.findall(r'"([^"]+)"', blocks[0]) != ["phone", "tablet"]:
    raise SystemExit("harmony_standard_device_types_must_be_phone_and_tablet")
PY

python3 - \
  "$ROOT/harmony/entry/src/main/cpp/CoreSessionNapi.cpp" \
  "$ROOT/harmony/entry/src/main/cpp/CoreInputOwnershipNapi.cpp" <<'PY'
import sys

def body(source, name):
    marker = "napi_value " + name + "("
    start = source.find(marker)
    if start < 0:
        raise ValueError(name + ":missing")
    opening = source.find("{", start)
    depth = 0
    for index in range(opening, len(source)):
        if source[index] == "{": depth += 1
        elif source[index] == "}":
            depth -= 1
            if depth == 0: return source[opening:index + 1]
    raise ValueError(name + ":unbalanced")

def validate(source, names):
    if source.count("napi_value Null(napi_env env)") != 1:
        raise ValueError("explicit-null-helper")
    for name in names:
        owner = body(source, name)
        if ": Null(env);" not in owner or "return nullptr;" in owner:
            raise ValueError(name + ":undefined-on-no-match")

session = open(sys.argv[1], encoding="utf-8").read()
input_owner = open(sys.argv[2], encoding="utf-8").read()
try:
    validate(session, ("CoreSessionHelloWireDecode",))
    validate(input_owner, ("CoreInputResetWireDecode", "CoreSessionControlWireDecode"))
except ValueError as error:
    raise SystemExit("harmony_wire_decode_null_contract:" + str(error))
try:
    validate(input_owner.replace(": Null(env);", ": nullptr;", 1),
             ("CoreInputResetWireDecode", "CoreSessionControlWireDecode"))
except ValueError as error:
    if str(error) != "CoreInputResetWireDecode:undefined-on-no-match":
        raise SystemExit("harmony_wire_decode_null_mutation_wrong_failure:" + str(error))
else:
    raise SystemExit("harmony_wire_decode_null_mutation_fixture_failed")
PY

for obsolete_source in \
  harmony/entry/src/main/ets/models/Role.ets \
  harmony/entry/src/main/ets/models/Peer.ets \
  harmony/entry/src/main/ets/services/discovery/Discovery.ets \
  harmony/entry/src/main/ets/services/connection/TunnelService.ets \
  harmony/entry/src/main/ets/services/connection/role/HostConnection.ets; do
  if [[ -e "$ROOT/$obsolete_source" ]]; then
    print -u2 -- "harmony_product_contains_placeholder_source: $obsolete_source"
    exit 1
  fi
done

DEVECO="${SC_DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
if [[ -n "${SC_HARMONY_NM:-}" ]]; then
  NM="$SC_HARMONY_NM"
elif [[ -x "$DEVECO/sdk/default/openharmony/native/llvm/bin/llvm-nm" ]]; then
  NM="$DEVECO/sdk/default/openharmony/native/llvm/bin/llvm-nm"
elif (( $+commands[llvm-nm] )); then
  NM="${commands[llvm-nm]}"
else
  print -u2 -- 'harmony_product_missing_tool: llvm-nm'
  exit 1
fi

if [[ -n "${SC_HARMONY_READELF:-}" ]]; then
  READELF="$SC_HARMONY_READELF"
elif [[ -x "$DEVECO/sdk/default/openharmony/native/llvm/bin/llvm-readelf" ]]; then
  READELF="$DEVECO/sdk/default/openharmony/native/llvm/bin/llvm-readelf"
elif (( $+commands[llvm-readelf] )); then
  READELF="${commands[llvm-readelf]}"
else
  print -u2 -- 'harmony_product_missing_tool: llvm-readelf'
  exit 1
fi

artifact_strings() {
  local hap="$1"
  local output="$2"
  if [[ ! -f "$hap" ]]; then
    print -u2 -- "harmony_product_missing_hap: $hap"
    return 1
  fi
  if ! unzip -p "$hap" ets/modules.abc | strings > "$output"; then
    print -u2 -- "harmony_product_missing_modules_abc: $hap"
    return 1
  fi
  if [[ ! -s "$output" ]]; then
    print -u2 -- "harmony_product_empty_modules_abc: $hap"
    return 1
  fi
}

native_symbols() {
  local hap="$1"
  local output="$2"
  local library="$3"
  local entry
  if grep -Fqx -- 'libs/arm64-v8a/libc++_shared.so' "$HAP_ENTRIES"; then
    print -u2 -- "harmony_product_contains_shared_stl: $hap"
    return 1
  fi
  entry="$(grep -E '^libs/arm64-v8a/libsuperconnect\.so$' "$HAP_ENTRIES" || true)"
  if [[ "$entry" != 'libs/arm64-v8a/libsuperconnect.so' ]]; then
    print -u2 -- "harmony_product_missing_native_library: $hap"
    return 1
  fi
  if ! unzip -p "$hap" "$entry" > "$library" || [[ ! -s "$library" ]]; then
    print -u2 -- "harmony_product_invalid_native_library: $hap"
    return 1
  fi
  strings "$library" > "$library.strings"
  if ! "$READELF" -d "$library" > "$library.dynamic"; then
    print -u2 -- "harmony_product_invalid_native_dynamic_table: $hap"
    return 1
  fi
  if grep -Fq -- '[libc++_shared.so]' "$library.dynamic"; then
    print -u2 -- "harmony_product_exact_member_needs_shared_stl: $hap"
    return 1
  fi
  "$NM" -D --defined-only "$library" > "$output"
}

require_text() {
  local file="$1"
  local needle="$2"
  local diagnostic="$3"
  if ! grep -Fq -- "$needle" "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

require_abc_token() {
  local file="$1" needle="$2" diagnostic="$3"
  if ! grep -Eq "(^|[^[:alnum:]_])${needle}([^[:alnum:]_]|$)|^.${needle}$" "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

forbid_text() {
  local file="$1"
  local needle="$2"
  local diagnostic="$3"
  if grep -Fq -- "$needle" "$file"; then
    print -u2 -- "$diagnostic: $needle"
    return 1
  fi
}

HAP_ENTRIES="$CHECK_TMP/standard.entries"
if ! unzip -Z1 "$STANDARD_HAP" > "$HAP_ENTRIES" || [[ ! -s "$HAP_ENTRIES" ]]; then
  print -u2 -- "harmony_product_invalid_archive_index: $STANDARD_HAP"
  exit 1
fi
STANDARD_STRINGS="$CHECK_TMP/standard.strings"
STANDARD_NATIVE_SYMBOLS="$CHECK_TMP/standard-native.symbols"
artifact_strings "$STANDARD_HAP" "$STANDARD_STRINGS"
native_symbols "$STANDARD_HAP" "$STANDARD_NATIVE_SYMBOLS" "$CHECK_TMP/standard-libsuperconnect.so"

for strings_file in "$STANDARD_STRINGS"; do
  # Standard owns both the verified receiver path and the AllDevice-gated source path. Both must
  # keep portable wire/crypto in Core while platform code owns capture, codec and socket effects.
  for active_name in coreWireAbiVersion coreEncodeFrame coreFrameDecoderNew \
    coreFrameDecoderPush coreEncodeInput coreEncodeVideoMeta coreParseVideoMeta coreAdmissionNew \
    coreAdmissionApply coreAdmissionSnapshot coreAdmissionFree coreAuthAbiVersion \
    coreAuthValidatePeerId coreAuthCreateProof coreAuthVerifyProof coreAuthPublicKey \
    coreAuthDerivePairKey coreAuthSealPairSecret coreAuthOpenPairSecret \
    coreAuthWireEncode coreAuthWireDecode \
    coreSessionAbiVersion coreSessionNew coreSessionApply coreSessionSnapshot \
    coreSessionFree coreSecureConnectionAbiVersion coreSecureConnectionNew \
    coreSecureConnectionApplySession coreSecureConnectionObserveRecordVersion \
    coreSecureConnectionRecordMaterialPrepared coreSecureConnectionRecordsActivated \
    coreSecureConnectionSnapshot coreSecureConnectionSealFrame \
    coreSecureConnectionSealVideoAsync coreSecureConnectionPush \
    coreSecureConnectionDrainEffects coreSecureConnectionFree \
    coreInputOwnershipAbiVersion coreInputOwnershipNew \
    coreInputOwnershipApply coreInputOwnershipSnapshot coreInputOwnershipFree \
    coreInputResetWireEncode coreInputResetWireDecode \
    coreSessionControlWireEncode coreSessionControlWireDecode \
    coreSessionHelloWireEncode coreSessionHelloWireDecode \
    coreControlEnvelopeDecode coreControlCapsUpdateEncode \
    coreControlTextEncode coreControlErrorEncode \
    coreControlSessionFatalErrorEncode coreControlUdpAuxEncode \
    coreControlAuxAnchorAcceptedEncode \
    coreCapabilityAbiVersion coreCapabilityNew coreCapabilityApply \
    coreCapabilitySnapshot coreCapabilityFree coreCapabilityWireEncode coreCapabilityWireDecode \
    coreCapabilityIntentV2New coreCapabilityIntentV2Apply coreCapabilityIntentV2Snapshot \
    coreCapabilityIntentV2Free coreListenerAbiVersion coreListenerNew \
    coreListenerApply coreListenerSnapshot coreListenerFree \
    coreReceiverPresentationAbiVersion coreReceiverPresentationNew \
    coreReceiverPresentationApply coreReceiverPresentationSnapshot \
    coreReceiverPresentationFree coreReceiverProgressAbiVersion \
    coreReceiverProgressNowUs coreReceiverProgressBegin coreReceiverProgressApply \
    coreReceiverProgressSnapshot coreReceiverProgressWireEncode coreReceiverProgressWireDecode \
    coreMediaRecoveryWireEncode coreMediaRecoveryWireDecode \
    coreKeyframeRequestWireEncode coreKeyframeRequestWireDecode \
    coreVideoConfigWireEncode coreVideoConfigWireDecode \
    commercialVerifierAvailable commercialGrantVerify CommercialGrantVerifier \
    HuksCommercialDeviceKey AssetCommercialGrantCache HarmonyCommercialAccessRuntime \
    CommercialDeviceProof CommercialLicenseServiceWire CommercialLicenseTransport \
    CommercialLicenseExchange \
    CommercialAccessGate CommercialLockedView \
    coreInputResetWireEncode coreInputResetWireDecode \
    coreReceiverProgressClose coreReceiverProgressWatchFrame \
    setReceiverProgressStageCallback coreMediaRecoveryAbiVersion \
    startSourceCapture stopSourceCapture; do
    require_abc_token "$strings_file" "$active_name" harmony_product_missing_active_core_call
  done
  for secure_owner in CoreSecureConnectionRuntime SecureRecordMaterialOwner; do
    require_abc_token "$strings_file" "$secure_owner" harmony_product_missing_secure_connection_owner
  done
  for source_owner in SourceConnectionOwner SourceCapabilityDriver SourceCredentialStore \
    SourceSessionHandshakeEffects SourceSharePanel SourceTcpSocketOwner SourceVideoWorkQueue; do
    require_abc_token "$strings_file" "$source_owner" harmony_product_missing_source_owner
  done
  forbid_text "$strings_file" CoreRecordRuntime harmony_product_contains_platform_record_owner
  for codec_call in coreCapabilityIntentV2AbiVersion \
    coreCapabilityIntentV2WireEncode coreCapabilityIntentV2WireDecode \
    coreCapabilityIntentV2ProfileWireEncode coreCapabilityIntentV2ProfileWireDecode; do
    require_abc_token "$strings_file" "$codec_call" harmony_product_missing_active_core_call
  done
  for presentation_name in CoreReceiverPresentationRuntime ListenerRebinding \
    MediaAnchorDecoded MediaRecoveryStarted InputRemote onBackPress RecoveryAnchorTracker \
    coreMediaRecoveryWireEncode coreMediaRecoveryWireDecode \
    coreKeyframeRequestWireEncode coreKeyframeRequestWireDecode; do
    require_text "$strings_file" "$presentation_name" harmony_product_missing_typed_presentation
  done
  for legacy_admission_oracle in \
    SessionAdmissionCompatibilityOracle \
    ListenerLifecycleCompatibilityOracle \
    'src/main/ets/services/connection/SessionAdmission'; do
    forbid_text "$strings_file" "$legacy_admission_oracle" \
      harmony_product_contains_legacy_admission_oracle
  done
  for legacy_wire_oracle in \
    WireCompatibilityOracle \
    FrameDecoderCompatibilityOracle \
    encodeFrameCompatibilityOracle \
    encodeInputCompatibilityOracle \
    hasVideoMetaCompatibilityOracle \
    parseVideoMetaCompatibilityOracle \
    CompatibilityVideoMetaParse \
    'src/main/ets/protocol/WireCompatibilityOracle'; do
    forbid_text "$strings_file" "$legacy_wire_oracle" \
      harmony_product_contains_legacy_wire_oracle
  done
  for legacy_auth_oracle in \
    AuthCryptoCompatibilityOracle \
    pairInfoBytes \
    contextMac \
    contextPad \
    deriveEcdhKey \
    newEphemeralKeyPair \
    hkdfSha256 \
    rawHmac \
    createMac \
    createKeyAgreement \
    createCipher \
    NID_X9_62_prime256v1 \
    'AES256|GCM|NoPadding'; do
    forbid_text "$strings_file" "$legacy_auth_oracle" \
      harmony_product_contains_legacy_auth_oracle
  done
  forbid_text "$strings_file" ReceiverPresentationCompatibilityOracle \
    harmony_product_contains_legacy_presentation_oracle
  for unsupported_source_stub in \
    HostConnection \
    UnsupportedHostInputSender \
    WiredTunnel \
    TunnelService; do
    forbid_text "$strings_file" "$unsupported_source_stub" \
      harmony_product_contains_unsupported_source_stub
  done
  forbid_text "$strings_file" 'Right Alt' harmony_product_claims_windows_escape_on_harmony
  for intent_name in SessionCapabilityIntentV2Driver ProductCapabilityProfileV2 \
    PeerCapabilityProfileV2 capabilityIntentNegotiationVersion; do
    require_text "$strings_file" "$intent_name" harmony_product_missing_active_intent_v2
  done
  for shadow_name in CapabilityIntentV2Shadow coreCapabilityIntentV2Shadow; do
    forbid_text "$strings_file" "$shadow_name" harmony_product_contains_intent_v2_shadow
  done
  for legacy_codec in FlatIntentObjectParser FlatProfileObjectParser ProfileScalar; do
    forbid_text "$strings_file" "$legacy_codec" harmony_product_contains_legacy_intent_codec
  done
done

for native_strings in "$CHECK_TMP/standard-libsuperconnect.so.strings"; do
  for descriptor in coreCapabilityIntentV2WireEncode coreCapabilityIntentV2WireDecode \
    coreCapabilityIntentV2ProfileWireEncode coreCapabilityIntentV2ProfileWireDecode \
    coreSecureConnectionAbiVersion coreSecureConnectionNew \
    coreSecureConnectionApplySession coreSecureConnectionObserveRecordVersion \
    coreSecureConnectionRecordMaterialPrepared coreSecureConnectionRecordsActivated \
    coreSecureConnectionSnapshot coreSecureConnectionSealFrame \
    coreSecureConnectionSealVideoAsync coreSecureConnectionPush \
    coreSecureConnectionDrainEffects coreSecureConnectionFree \
    coreVideoConfigWireEncode coreVideoConfigWireDecode \
    coreControlEnvelopeDecode coreControlCapsUpdateEncode \
    coreControlTextEncode coreControlErrorEncode \
    coreControlSessionFatalErrorEncode coreControlUdpAuxEncode \
    coreControlAuxAnchorAcceptedEncode commercialGrantVerify \
    coreEncodeVideoMeta startSourceCapture stopSourceCapture; do
    if ! grep -Fqx -- "$descriptor" "$native_strings"; then
      print -u2 -- "harmony_product_missing_native_descriptor: $descriptor"; exit 1
    fi
  done
done

for source_library in libnative_avscreen_capture.so libnative_buffer.so libnative_media_venc.so; do
  require_text "$CHECK_TMP/standard-libsuperconnect.so.dynamic" \
    "[$source_library]" harmony_product_missing_source_native_runtime
done

for symbols_file in "$STANDARD_NATIVE_SYMBOLS"; do
  observer_exact_count="$(/usr/bin/awk '$NF == "sc_harmony_core_abi_observe_fd_v1" { count++ } END { print count + 0 }' "$symbols_file")"
  observer_surface_count="$(/usr/bin/awk 'index($NF, "sc_harmony_core_abi_observe") == 1 { count++ } END { print count + 0 }' "$symbols_file")"
  if [[ "$observer_exact_count" == 0 ]]; then
    print -u2 -- 'harmony_product_missing_active_core_symbol: sc_harmony_core_abi_observe_fd_v1'
    exit 1
  fi
  if [[ "$observer_exact_count" != 1 || "$observer_surface_count" != 1 ]]; then
    print -u2 -- "harmony_product_invalid_core_abi_observer_surface: exact=$observer_exact_count surface=$observer_surface_count"
    exit 1
  fi
  for static_runtime_symbol in __cxa_throw __dynamic_cast __gxx_personality_v0; do
    forbid_text "$symbols_file" "$static_runtime_symbol" \
      harmony_product_exports_static_stl_runtime
  done
  forbid_text "$symbols_file" sc_core_test_panic_v1 \
    harmony_product_contains_test_only_core_symbol
  forbid_text "$symbols_file" sc_harmony_core_bridge_smoke \
    harmony_product_contains_core_bridge_smoke
  forbid_text "$symbols_file" sc_harmony_core_policy_smoke \
    harmony_product_contains_legacy_policy_smoke
  forbid_text "$symbols_file" RunCorePolicySmokeFixture \
    harmony_product_contains_test_policy_smoke
  forbid_text "$symbols_file" sc_harmony_capability_intent_v2_shadow_marker \
    harmony_product_contains_intent_v2_shadow_marker
  for symbol in sc_harmony_core_abi_observe_fd_v1 \
    sc_commercial_grant_verify_v1 \
    sc_harmony_wire_active_marker_v1 sc_core_abi_version_v1 \
    sc_core_abi_identity_v1 sc_frame_encode_v1 sc_frame_decoder_new_v1 \
    sc_input_encode_v1 sc_input_decode_v1 \
    sc_input_sequenced_encode_v1 sc_input_sequenced_decode_v1 \
    sc_video_meta_encode_v1 sc_video_meta_decode_v1 \
    sc_harmony_admission_active_marker_v1 sc_admission_new_v1 sc_admission_apply_v1 \
    sc_admission_snapshot_v1 sc_admission_free_v1 sc_harmony_auth_active_marker_v1 \
    sc_auth_peer_id_validate_v1 sc_auth_proof_create_v1 sc_auth_proof_verify_v1 \
    sc_auth_p256_public_from_private_v1 sc_auth_pair_key_derive_v1 \
    sc_auth_pair_secret_seal_v1 sc_auth_pair_secret_open_v1 \
    sc_auth_wire_encode_v1 sc_auth_wire_decode_v1 \
    sc_harmony_session_active_marker_v1 sc_session_new_v1 sc_session_apply_v1 \
    sc_session_snapshot_v1 sc_session_free_v1 sc_harmony_capability_active_marker_v1 \
    sc_harmony_secure_connection_active_marker_v1 sc_secure_connection_new_v1 \
    sc_secure_connection_free_v1 sc_secure_connection_observe_record_version_v1 \
    sc_secure_connection_apply_session_v1 sc_secure_connection_record_material_prepared_v1 \
    sc_secure_connection_records_activated_v1 sc_secure_connection_pop_effect_v1 \
    sc_secure_connection_snapshot_v1 sc_secure_connection_seal_frame_v1 \
    sc_secure_connection_push_v1 sc_secure_connection_next_inbound_v1 \
    sc_secure_connection_consume_inbound_v1 \
    sc_harmony_input_ownership_active_marker_v1 sc_input_ownership_new_v1 \
    sc_input_ownership_apply_v1 sc_input_ownership_snapshot_v1 sc_input_ownership_free_v1 \
    sc_capability_negotiation_new_v1 sc_capability_negotiation_apply_v1 \
    sc_capability_negotiation_snapshot_v1 sc_capability_negotiation_free_v1 \
    sc_harmony_capability_intent_v2_active_marker_v2 \
    sc_capability_intent_negotiation_new_v2 sc_capability_intent_negotiation_apply_v2 \
    sc_capability_intent_negotiation_snapshot_v2 sc_capability_intent_negotiation_free_v2 \
    sc_capability_intent_wire_encode_v2 sc_capability_intent_wire_decode_v2 \
    sc_capability_intent_profile_wire_encode_v2 sc_capability_intent_profile_wire_decode_v2 \
    sc_harmony_listener_active_marker_v1 sc_listener_lifecycle_new_v1 \
    sc_listener_lifecycle_apply_v1 sc_listener_lifecycle_snapshot_v1 \
    sc_listener_lifecycle_free_v1 sc_harmony_receiver_presentation_active_marker_v1 \
    sc_receiver_presentation_new_v1 sc_receiver_presentation_apply_v1 \
    sc_receiver_presentation_snapshot_v1 sc_receiver_presentation_free_v1 \
    sc_harmony_receiver_progress_active_marker_v1 \
    sc_receiver_progress_new_v1 sc_receiver_progress_apply_v1 \
    sc_receiver_progress_snapshot_v1 sc_receiver_progress_free_v1 \
    sc_receiver_progress_wire_encode_v1 sc_receiver_progress_wire_decode_v1 \
    sc_media_recovery_wire_encode_v1 sc_media_recovery_wire_decode_v1 \
    sc_keyframe_request_wire_encode_v1 sc_keyframe_request_wire_decode_v1 \
    sc_video_config_wire_encode_v1 sc_video_config_wire_decode_v1 \
    sc_input_reset_wire_encode_v1 sc_input_reset_wire_decode_v1 \
    sc_session_control_wire_encode_v1 sc_session_control_wire_decode_v1 \
    sc_session_hello_wire_encode_v1 sc_session_hello_wire_decode_v1 \
    sc_control_envelope_decode_v1 sc_control_caps_update_wire_encode_v1 \
    sc_control_text_wire_encode_v1 sc_control_error_wire_encode_v1 \
    sc_control_session_fatal_error_wire_encode_v1 sc_control_udp_aux_wire_encode_v1 \
    sc_control_aux_anchor_accepted_wire_encode_v1 \
    sc_capability_wire_encode_v1 sc_capability_wire_decode_v1 \
    sc_harmony_media_recovery_active_marker_v1 sc_media_recovery_new_v1 \
    sc_media_recovery_apply_v1 sc_media_recovery_snapshot_v1 sc_media_recovery_free_v1; do
    if ! grep -Eq "[[:space:]]${symbol}$" "$symbols_file"; then
      print -u2 -- "harmony_product_missing_active_core_symbol: $symbol"
      exit 1
    fi
  done
done
print -- 'ok: Harmony standard HAP contains active Rust ABIs and typed receiver/source composition'

require_abc_token "$STANDARD_STRINGS" sc_harmony_standard_composition_v1 \
  harmony_standard_missing_product_marker
require_abc_token "$STANDARD_STRINGS" sc_harmony_authenticated_records_v1 \
  harmony_standard_missing_authenticated_record_marker
for product_name in TcpServerTransport ReceiverProgress WorkerUdpVideoReceiver \
  UdpVideoReceiver UdpVideoWorker; do
  require_abc_token "$STANDARD_STRINGS" "$product_name" harmony_standard_missing_product_capability
done
for retired_marker in sc_harmony_free_composition_v1 sc_harmony_vip_composition_v1; do
  forbid_text "$STANDARD_STRINGS" "$retired_marker" harmony_standard_contains_retired_edition
done

print -- 'ok: Harmony has one full standard HAP boundary'
