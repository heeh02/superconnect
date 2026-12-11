#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h}
sdk=/Applications/Xcode-beta.app/Contents/Developer/Platforms/iPhoneOS.platform/Developer/SDKs/iPhoneOS27.0.sdk
simulator_sdk=/Applications/Xcode-beta.app/Contents/Developer/Platforms/iPhoneSimulator.platform/Developer/SDKs/iPhoneSimulator27.0.sdk
macos_sdk=/Applications/Xcode-beta.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk
swiftc=/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc
header="$repo/ipados/Sources/SuperconnectIPadCoreFFI/include/SuperconnectIPadCoreFFI.h"
sources=("$repo"/ipados/Sources/SuperconnectIPadAdapter/*.swift)
app_sources=("$repo"/ipados/App/*.swift)
protocol_sources=()
commercial_sources=()
for source in "${sources[@]}"; do
  case "${source:t}" in
    IPadStore*|IPadCommercial*) commercial_sources+=("$source") ;;
    *) protocol_sources+=("$source") ;;
  esac
done
module_cache="$repo/.build/ipados-clang-module-cache"
archive_fixture="$(mktemp -d "${TMPDIR:-/tmp}/sc-ipados-archive.XXXXXX")"
trap 'rm -rf "$archive_fixture"' EXIT

test -d "$sdk"
test -d "$simulator_sdk"
test -d "$macos_sdk"
test -x "$swiftc"
test -f "$header"
test -x "$repo/ipados/require-core-archive.sh"
test -x "$repo/ipados/build-core-archives.sh"
test -x "$repo/ipados/build-app-store.sh"
test -f "$repo/ipados/App/commercial-license-config.json"
test -f "$repo/tools/ipados_release_manifest.py"
test -f "$repo/tools/ipados_release_manifest_v3.py"
test -x "$repo/tools/check-ipados-xcode-integration.sh"
mkdir -p "$module_cache"
export CLANG_MODULE_CACHE_PATH="$module_cache"

# The Store reference transport owns bounded commercial JSON outside the casting protocol. Keep the
# protocol/parser-shadow ban over every other adapter source.
if rg -n 'JSONSerialization|JSONDecoder|JSONEncoder|JSON\.parse|ReplayKit|RPBroadcastSampleHandler|Free|VIP' \
  "${protocol_sources[@]}"; then
  print -u2 'ipados_adapter_contains_platform_protocol_or_retired_sku'
  exit 1
fi
if rg -ni 'SC-AUTH|SC-RECORD|sc_(?:frame|session|capability|record|auth)_' \
  "${commercial_sources[@]}"; then
  print -u2 'ipados_commercial_adapter_contains_casting_wire_authority'
  exit 1
fi

for token in sc_core_abi_version_v1 sc_core_abi_identity_v1 sc_input_encode_v1 \
  sc_frame_decoder_new_v1 sc_frame_decoder_push_v1 sc_frame_decoder_next_v1 \
  sc_frame_decoder_consume_v1 sc_frame_encode_v1 NWListener IPadResponderSession \
  sc_auth_proof_create_v1 sc_record_sealer_new_v1 sc_session_new_v1 \
  sc_secure_connection_new_v1 sc_secure_connection_observe_record_version_v1 \
  sc_secure_connection_apply_session_v1 sc_secure_connection_record_material_prepared_v1 \
  sc_secure_connection_records_activated_v1 sc_secure_connection_seal_frame_v1 \
  sc_secure_connection_push_v1 sc_secure_connection_next_inbound_v1 \
  sc_secure_connection_consume_inbound_v1 IPadCanonicalSecureConnection \
  sc_listener_lifecycle_new_v1 sc_listener_lifecycle_apply_v1 \
  sc_listener_lifecycle_free_v1 \
  sc_receiver_progress_new_v1 sc_receiver_progress_apply_v1 \
  sc_receiver_progress_snapshot_v1 sc_receiver_progress_free_v1 \
  sc_receiver_progress_wire_encode_v1 \
  sc_ipados_standard_composition_v1 \
  sc_capability_negotiation_new_v1 \
  sc_video_config_wire_encode_v1 sc_video_config_wire_decode_v1 \
  sc_session_hello_wire_encode_v1 sc_session_hello_wire_decode_v1 \
  ScSessionHelloWireV1 \
  sc_video_meta_decode_v1 CMVideoFormatDescriptionCreateFromH264ParameterSets \
  CMSampleBufferCreateReady VTDecompressionSessionDecodeFrame \
  AVSampleBufferDisplayLayer NWConnection; do
  count=$(rg -o --fixed-strings "$token" "$repo/ipados/Sources" | wc -l | tr -d ' ')
  (( count > 0 )) || { print -u2 "ipados_adapter_missing:$token"; exit 1; }
done

responder="$repo/ipados/Sources/SuperconnectIPadAdapter/IPadResponderSession.swift"
artifact_owner="$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSessionArtifactOwner.swift"
for token in 'reducer.push(bytes)' 'frame.control' 'reducer.observeRecordVersion' \
  'reducer.recordMaterialPrepared' 'reducer.recordsActivated' 'reducer.sealFrame' \
  'snapshot.records_active == 1'; do
  rg -q --fixed-strings "$token" "$responder" || {
    print -u2 "ipados_secure_product_route_missing:$token"; exit 1
  }
done
for token in 'private let artifactOwner = IPadSessionArtifactOwner()' \
  'defer { clearSensitiveState() }' 'deinit { artifactOwner.clear() }'; do
  rg -q --fixed-strings "$token" "$responder" || {
    print -u2 "ipados_sensitive_owner_route_missing:$token"; exit 1
  }
done
for token in 'private var artifacts' 'private var activeSecret: Data?' \
  'private var responderChallenge: Data?' 'private var initiatorChallenge: Data?' \
  'if var value = activeSecret'; do
  if rg -q --fixed-strings "$token" "$responder"; then
    print -u2 "ipados_sensitive_owner_shadow_present:$token"; exit 1
  fi
done
for token in 'final class IPadSessionArtifactOwner' 'func clear()' \
  'if var value = artifacts.removeValue' 'wipe(&value.sealed)' \
  'wipe(&value.salt)' 'wipe(&value.nonce)' 'slots.removeAll'; do
  rg -q --fixed-strings "$token" "$artifact_owner" || {
    print -u2 "ipados_sensitive_owner_contract_missing:$token"; exit 1
  }
done
if rg -n 'IPadCanonicalFrameDecoder|IPadCanonicalRecordRuntime|records\.open|records\.seal' \
  "$responder"; then
  print -u2 'ipados_responder_retains_component_secure_session_shadow'; exit 1
fi

pbx="$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
for retired_source in IPadScreenCaptureSource.swift IPadBonjourDiscovery.swift; do
  if rg -q --fixed-strings "$retired_source" "$pbx"; then
    print -u2 "ipados_retired_source_in_product:$retired_source"
    exit 1
  fi
done
for source_file in \
  IPadCanonicalCapabilityIntent.swift \
  IPadResponderSessionIngress.swift \
  IPadResponderSessionLifecycle.swift \
  IPadSourceCaptureOwner.swift \
  IPadSourceH264Encoder.swift \
  IPadSourceMediaPipeline.swift \
  IPadSourceReceiverDiscovery.swift \
  IPadSourceSampleTimestamp.swift \
  IPadSourceScreenCapture.swift \
  IPadSourceSession.swift \
  IPadSourceSessionAuthentication.swift \
  IPadSourceSessionIngress.swift \
  IPadReceiverLifecycle.swift \
  IPadSourceComposition.swift \
  IPadSourceEntryPolicy.swift \
  IPadSourcePresentation.swift; do
  rg -q --fixed-strings "$source_file in Sources" "$pbx" || {
    print -u2 "ipados_source_not_in_product:$source_file"
    exit 1
  }
done
python3 - "$pbx" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read().splitlines()
ids = [m.group(1) for line in text
       if (m := re.match(r"\s*([0-9A-F]{24}) /\*.*\*/ = \{isa = ", line))]
if len(ids) != len(set(ids)):
    raise SystemExit("ipados_duplicate_pbx_object_id")
PY

xcrun --toolchain /Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain \
  clang -fsyntax-only -target arm64-apple-ios17.0 -isysroot "$sdk" \
  -include "$header" -x c /dev/null
"$swiftc" -typecheck -swift-version 6 -warnings-as-errors \
  -target arm64-apple-ios17.0 -sdk "$sdk" \
  -module-cache-path "$module_cache" -import-objc-header "$header" \
  -parse-as-library "${sources[@]}" "${app_sources[@]}"

zsh "$repo/ipados/build-wave-email-gui-tests.sh"

clang=/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/clang
ar=/Applications/Xcode-beta.app/Contents/Developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/ar
printf 'int sc_fixture;\n' | "$clang" -target arm64-apple-macos11 -isysroot "$macos_sdk" -x c -c - \
  -o "$archive_fixture/macos.o"
printf 'int sc_fixture;\n' | "$clang" -target arm64-apple-ios17 -isysroot "$sdk" -x c -c - \
  -o "$archive_fixture/ios.o"
printf 'int sc_fixture;\n' | "$clang" -target arm64-apple-ios17-simulator \
  -isysroot "$simulator_sdk" -x c -c - \
  -o "$archive_fixture/ios-simulator.o"
"$ar" rcs "$archive_fixture/macos.a" "$archive_fixture/macos.o"
"$ar" rcs "$archive_fixture/ios.a" "$archive_fixture/ios.o"
"$ar" rcs "$archive_fixture/ios-simulator.a" "$archive_fixture/ios-simulator.o"
if "$repo/tools/build-core-ffi.sh" --verify-archive "$archive_fixture/macos.a" \
  --target aarch64-apple-ios --profile ffi-release >/dev/null 2>&1; then
  print -u2 'ipados_archive_gate_accepted_macos_archive'
  exit 1
fi
if "$repo/tools/build-core-ffi.sh" --verify-archive "$archive_fixture/ios-simulator.a" \
  --target aarch64-apple-ios --profile ffi-release >/dev/null 2>&1; then
  print -u2 'ipados_archive_gate_accepted_simulator_archive'
  exit 1
fi
"$repo/tools/build-core-ffi.sh" --verify-archive "$archive_fixture/ios.a" \
  --target aarch64-apple-ios --profile ffi-release >/dev/null
"$repo/tools/build-core-ffi.sh" --verify-archive "$archive_fixture/ios-simulator.a" \
  --target aarch64-apple-ios-sim --profile ffi-release >/dev/null

plutil -lint "$repo/ipados/App/Info.plist" "$repo/ipados/App/PrivacyInfo.xcprivacy" >/dev/null
plutil -lint "$repo/ipados/store/ExportOptions-AppStore.example.plist" >/dev/null
python3 -m json.tool "$repo/ipados/App/Assets.xcassets/Contents.json" >/dev/null
python3 -m json.tool \
  "$repo/ipados/App/Assets.xcassets/AppIcon.appiconset/Contents.json" >/dev/null
plutil -extract CFBundleIdentifier raw "$repo/ipados/App/Info.plist" | \
  grep -qx 'com.superconnect.ipad'
plutil -extract NSBonjourServices.0 raw "$repo/ipados/App/Info.plist" | \
  grep -qx '_superconnect._tcp'
rg -q 'require-core-archive\.sh' "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q -- '--verify-archive' "$repo/ipados/require-core-archive.sh"
for token in SC_IPADOS_CORE_ARCHIVE SC_IPADOS_CORE_RECEIPT \
  SC_IPADOS_CORE_ABI_MANIFEST core-ffi-receipt-v1.json core-abi-manifest-v1.json \
  SC_IPADOS_COMMERCIAL_ARCHIVE build-commercial-ffi.sh \
  'build-core-ffi.sh" --target aarch64-apple-ios --profile ffi-release --variant full' \
  ipados_xcode_unsigned_canonical_integration_ok; do
  rg -q --fixed-strings "$token" "$repo/tools/check-ipados-xcode-integration.sh"
done
if rg -q 'core-stubs\.s|\.globl _\$symbol' "$repo/tools/check-ipados-xcode-integration.sh"; then
  print -u2 'ipados_xcode_integration_uses_unreceipted_stubs'
  exit 1
fi
if rg -n 'nm .*\|.*grep -q' "$repo/tools/check-ipados-xcode-integration.sh"; then
  print -u2 'ipados_xcode_integration_has_pipefail_sigpipe_probe'
  exit 1
fi
for token in aarch64-apple-ios aarch64-apple-ios-sim ipados_core_target_missing \
  SC_CORE_CARGO_TARGET_DIR ipados_core_device_archive ipados_core_device_receipt \
  ipados_core_simulator_archive ipados_core_simulator_receipt \
  ipados_commercial_device_archive ipados_commercial_simulator_archive; do
  rg -q --fixed-strings "$token" "$repo/ipados/build-core-archives.sh"
done
rg -q 'Assets\.xcassets in Resources' "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q 'commercial-license-config\.json in Resources' "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q 'IPadCommercialAccess\.swift in Sources' "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q 'IPadCommercialGrantVerifier\.swift in Sources' "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q --fixed-strings 'storeVerificationUrl' "$repo/ipados/App/commercial-license-config.json"
rg -q --fixed-strings 'configuration.storeVerificationURL' \
  "$repo/ipados/App/IPadCommercialAccess.swift"
for token in 'setButtonsEnabled(coordinator != nil)' 'awaitingSignedGrant' \
  'purchaseCoordinator' 'configureStore(' 'onGrantChanged'; do
  rg -q --fixed-strings "$token" "$repo/ipados/App/IPadCommercialAccess.swift"
done
for token in 'unlockAndStartReceiver()' 'lockAndStopReceiver()' 'suspendReceiver()'; do
  rg -q --fixed-strings "$token" "$repo/ipados/App/SuperconnectIPadApp.swift"
done
if rg -n 'grant\s*=\s*\.(supporter|allDevice)' "$repo/ipados/App"; then
  print -u2 'ipados_storekit_local_grant_present'
  exit 1
fi
for store_source in IPadStorePurchaseCoordinator.swift IPadStoreKit2Effect.swift \
  IPadStoreReferenceHTTPTransport.swift; do
  rg -q --fixed-strings "$store_source in Sources" "$pbx"
done
for commercial_source in IPadCommercialLicenseConfiguration.swift \
  IPadCommercialDeviceProof.swift IPadCommercialDeviceKeyStore.swift \
  IPadCommercialGrantCache.swift IPadCommercialLicenseServiceWire.swift \
  IPadCommercialLicenseHTTPTransport.swift IPadCommercialAccessRuntime.swift \
  IPadCommercialLicenseExchange.swift IPadCommercialStrictJSON.swift; do
  rg -q --fixed-strings "$commercial_source in Sources" "$pbx"
done
for token in 'Product.products(for:' '.appAccountToken(appAccountToken)' 'AppStore.sync()' \
  'Transaction.currentEntitlements' 'Transaction.updates'; do
  rg -q --fixed-strings "$token" \
    "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadStoreKit2Effect.swift"
done
for token in '/v1/store/verify' 'IPadCommercialStrictJSON.exactObject' 'protectedFactsMatch' \
  'awaitingSignedGrant' 'IPadCommercialAccountSession'; do
  rg -qi --fixed-strings "$token" \
    "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadStoreReferenceHTTPTransport.swift" \
    "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialStrictJSON.swift" \
    "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadStorePurchaseCoordinator.swift"
done
for token in 'ecdsaSignatureMessageX962SHA256' \
  'kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly' 'SC-DEVICE-PROOF-v1' \
  'SC-LICENSE-HTTP-v1' 'IPadCommercialGrantVerifier.verify' \
  'cache.store(IPadCommercialCachedGrant' 'licenseExchange.enroll()' \
  'licenseExchange.refresh()' 'grantRefreshID == refreshID' \
  'Task.checkCancellation()'; do
  rg -q --fixed-strings "$token" \
    "$repo/ipados/Sources/SuperconnectIPadAdapter" "$repo/ipados/App/IPadCommercialAccess.swift"
done
rg -q 'sc_commercial_grant_verify_v1' \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantVerifier.swift"
rg -q 'IPadH264SampleBuilder\.swift in Sources' \
  "$repo/ipados/SuperconnectIPad.xcodeproj/project.pbxproj"
rg -q 'IPadCanonicalListenerLifecycle\.swift in Sources' "$pbx"
rg -q 'IPadH264Decoder\.swift in Sources' "$pbx"
rg -q 'IPadCanonicalReceiverProgress\.swift in Sources' "$pbx"
rg -q 'private let lifecycle: IPadCanonicalListenerLifecycle' \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadReceiverListener.swift"
rg -q --fixed-strings 'for effect in try lifecycle.apply(event)' \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadReceiverListener.swift"
[[ "$(rg -c 'STRIP_STYLE = "non-global"' "$pbx")" == 1 ]]
[[ "$(rg -c 'ALWAYS_SEARCH_USER_PATHS = NO' "$pbx")" == 2 ]]
[[ "$(rg -c 'SDKROOT = iphoneos;' "$pbx")" == 2 ]]
[[ "$(rg -c '_sc_ipados_standard_composition_v1' "$pbx")" == 2 ]]
[[ "$(rg -c '_sc_commercial_grant_verify_v1' "$pbx")" == 2 ]]
[[ "$(rg -c -- '-lsuperconnect_commercial' "$pbx")" == 2 ]]
sed -n '/000000000703 .* Release/,/name = Release/p' "$pbx" | \
  grep -q 'STRIP_STYLE = "non-global"'
icon="$repo/ipados/App/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png"
test -f "$icon"
[[ "$(sips -g pixelWidth "$icon" | tail -1 | tr -dc '0-9')" == 1024 ]]
[[ "$(sips -g pixelHeight "$icon" | tail -1 | tr -dc '0-9')" == 1024 ]]
[[ "$(sips -g hasAlpha "$icon" | tail -1 | awk '{print $2}')" == no ]]
mkdir -p "$archive_fixture/assets"
if ! /Applications/Xcode-beta.app/Contents/Developer/usr/bin/actool \
    "$repo/ipados/App/Assets.xcassets" --compile "$archive_fixture/assets" \
    --platform iphoneos --minimum-deployment-target 17.0 --target-device ipad \
    --app-icon AppIcon --output-partial-info-plist "$archive_fixture/assets.plist" \
    --warnings --errors --notices --output-format human-readable-text \
    >"$archive_fixture/actool.log" 2>&1; then
  cat "$archive_fixture/actool.log" >&2
  exit 1
fi
for release_token in app-store-connect SC_IPADOS_EXPECTED_TEAM_ID \
  SC_IPADOS_EXPECTED_CERT_SHA256 ipados_release_identity.py \
  SC_IPADOS_CORE_RECEIPT SC_IPADOS_CORE_ABI_MANIFEST core_ffi_receipt.py \
  SC_IPADOS_COMMERCIAL_ARCHIVE \
  aarch64-apple-ios ipados_release_archive_signer_mismatch \
  ipados_release_exported_signer_mismatch ipados_release_published_hash_mismatch \
  'sha256=' harmony_release_publish.py; do
  rg -q --fixed-strings "$release_token" "$repo/ipados/build-app-store.sh"
done
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/tools/tests/test_ipados_release_identity.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/tools/tests/test_ipados_release_manifest.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/tools/tests/test_ipados_release_manifest_v3.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/ipados/Tests/test_ipados_commercial_license_config.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/ipados/Tests/test_ipados_release_reinspection.py"
zsh "$repo/tools/tests/check-ipados-app-store-fixture.sh"
zsh "$repo/tools/check-ipados-store-purchase.sh"
zsh "$repo/tools/check-ipados-canonical-runtime.sh"
zsh "$repo/tools/check-ipados-xcode-integration.sh"

print 'ipados_adapter_ok'
