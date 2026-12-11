#!/bin/zsh
set -euo pipefail

root=${0:A:h:h}
toolchain_lock="$root/release/TOOLCHAINS.lock.json"
developer=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
swiftc="$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
sdk="$developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk"
build_root=$(mktemp -d /tmp/sc-ipados-wave-email-gui.XXXXXX)
commercial_output="$build_root/commercial"
commercial_cargo="$build_root/commercial-cargo"
case "$(uname -m)" in
  arm64) target=aarch64-apple-darwin ;;
  x86_64) target=x86_64-apple-darwin ;;
  *) print -u2 'ipados_wave_email_gui_unsupported_host_arch'; exit 73 ;;
esac
archive="$commercial_output/$target/ffi-release/libsuperconnect_commercial.a"

[[ -f "$toolchain_lock" && ! -L "$toolchain_lock" ]] || {
  print -u2 'ipados_wave_email_gui_toolchain_lock_missing_or_unsafe'
  exit 73
}
[[ -x "$swiftc" && -d "$sdk" ]] || {
  print -u2 'ipados_wave_email_gui_missing_host_toolchain'
  exit 73
}

SC_COMMERCIAL_FFI_OUTPUT_ROOT="$commercial_output" \
SC_COMMERCIAL_CARGO_TARGET_DIR="$commercial_cargo" \
  zsh "$root/tools/build-commercial-ffi.sh" --target "$target" >/dev/null

module_cache="$build_root/module-cache"
mkdir -p "$module_cache"
CLANG_MODULE_CACHE_PATH="$module_cache" "$swiftc" \
  -swift-version 6 -warnings-as-errors -strict-concurrency=complete -parse-as-library \
  -D IPAD_ACCOUNT_DELETION_FIXTURE \
  -target "$(uname -m)-apple-macos13.0" -sdk "$sdk" \
  -module-cache-path "$module_cache" \
  -import-objc-header "$root/ipados/Sources/SuperconnectIPadCoreFFI/include/SuperconnectIPadCoreFFI.h" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialStrictJSON.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialActivationOwner.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialEmailAccountSession.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialEmailTransport.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialEmailWire.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadAccountDeletion.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceProof.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceKeyStore.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantCache.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseServiceWire.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseHTTPTransport.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseConfiguration.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialAccessRuntime.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseExchange.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadVideoPipelineWorker.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadGUIProjection.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStorePurchaseCoordinator.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStoreKit2Effect.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStoreReferenceHTTPTransport.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantVerifier.swift" \
  "$root/ipados/App/IPadCommercialAccess.swift" \
  "$root/ipados/Tests/IPadEmailActivationGUIWorkerCheck.swift" \
  -Xlinker -force_load -Xlinker "$archive" \
  -Xlinker -u -Xlinker _sc_commercial_grant_verify_v1 \
  -o "$build_root/check"

"$build_root/check"
print "ipados_wave_email_gui_host_build_root:$build_root"
