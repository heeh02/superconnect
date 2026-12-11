#!/bin/zsh
set -euo pipefail

repo=${0:A:h:h}
case "$(uname -m)" in
  arm64) target=aarch64-apple-darwin ;;
  x86_64) target=x86_64-apple-darwin ;;
  *) print -u2 'ipados_host_runtime_unsupported_arch'; exit 1 ;;
esac
profile=ffi-release
build="$repo/.build/ipados-canonical-runtime"
archive="$repo/.build/core-ffi/$target/$profile/libsuperconnect_core.a"
commercial_output="$repo/.build/ipados-commercial-host-runtime"
commercial_archive="$commercial_output/$target/$profile/libsuperconnect_commercial.a"
if [[ -x /Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcrun ]]; then
  xcrun=/Applications/Xcode-beta.app/Contents/Developer/usr/bin/xcrun
else
  xcrun=$(command -v xcrun)
fi
swiftc=${SC_SWIFTC:-$($xcrun --find swiftc)}
sdk=${SC_MACOS_SDK:-$($xcrun --sdk macosx --show-sdk-path)}
header="$repo/ipados/Sources/SuperconnectIPadCoreFFI/include/SuperconnectIPadCoreFFI.h"

"$repo/tools/build-core-ffi.sh" --target "$target" --profile "$profile" >/dev/null
SC_COMMERCIAL_FFI_OUTPUT_ROOT="$commercial_output" \
SC_COMMERCIAL_CARGO_TARGET_DIR="$repo/.build/ipados-commercial-host-runtime-cargo" \
  "$repo/tools/build-commercial-ffi.sh" --target "$target" >/dev/null
mkdir -p "$build/module-cache"

common=(
  -swift-version 6 -warnings-as-errors -parse-as-library
  -target "$(uname -m)-apple-macos13.0" -sdk "$sdk"
  -module-cache-path "$build/module-cache" -import-objc-header "$header"
)
core_abi=(
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCoreABI.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalReceiverProgress.swift"
)
session_sources=(
  "${core_abi[@]}"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadRuntimeInterfaces.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadLocalNetworkTransport.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalAuth.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalSession.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalCapability.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalCapabilityIntent.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSessionArtifactOwner.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadReceiverMediaRecovery.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadResponderSession.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadResponderSessionIngress.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadResponderSessionLifecycle.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSourceSession.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSourceConnectionRecoveryOwner.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSourceMediaRecoveryOwner.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSourceSessionAuthentication.swift"
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadSourceSessionIngress.swift"
)

compile_core_check() {
  CLANG_MODULE_CACHE_PATH="$build/module-cache" "$swiftc" "${common[@]}" "$@" \
    -Xlinker -force_load -Xlinker "$archive"
}

PYTHONDONTWRITEBYTECODE=1 python3 "$repo/ipados/Tests/test_ipados_source_slice.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/ipados/Tests/test_ipados_background_lifecycle.py"
PYTHONDONTWRITEBYTECODE=1 python3 "$repo/ipados/Tests/test_ipados_source_cancellation.py"

compile_core_check \
  "${session_sources[@]}" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalListenerLifecycle.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadReceiverListener.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalRecord.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadH264SampleBuilder.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadH264Decoder.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantVerifier.swift" \
  "$repo/ipados/Tests/IPadCanonicalRuntimeCheck.swift" \
  -Xlinker -u -Xlinker _sc_commercial_grant_verify_v1 \
  -L "${commercial_archive:h}" -lsuperconnect_commercial \
  -o "$build/check"
"$build/check"

compile_core_check \
  "${session_sources[@]}" \
  "$repo/ipados/Tests/IPadSourceCanonicalRuntimeCheck.swift" \
  -o "$build/source-runtime-check"
"$build/source-runtime-check"

compile_core_check \
  "${core_abi[@]}" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalCapabilityIntent.swift" \
  "$repo/ipados/Tests/IPadCapabilityIntentInteropCheck.swift" \
  -o "$build/intent-interop-check"
"$build/intent-interop-check"

compile_core_check \
  "${core_abi[@]}" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadRuntimeInterfaces.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadLocalNetworkTransport.swift" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalCapability.swift" \
  "$repo/ipados/Tests/IPadCanonicalCapabilityOffererTransportCheck.swift" \
  -o "$build/legacy-capability-check"
"$build/legacy-capability-check"

compile_core_check \
  "${core_abi[@]}" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCanonicalSession.swift" \
  "$repo/ipados/Tests/IPadCanonicalSecureConnectionConfigurationCheck.swift" \
  -o "$build/secure-configuration-check"
"$build/secure-configuration-check"

CLANG_MODULE_CACHE_PATH="$build/module-cache" "$swiftc" "${common[@]}" \
  "$repo/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantVerifier.swift" \
  "$repo/ipados/App/IPadSourceEntryPolicy.swift" \
  "$repo/ipados/Tests/IPadSourceAppCompositionCheck.swift" \
  -Xlinker -force_load -Xlinker "$commercial_archive" \
  -o "$build/source-app-composition-check"
"$build/source-app-composition-check"

print 'ipados_source_host_ok'
