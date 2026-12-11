#!/bin/zsh
set -euo pipefail

root=${0:A:h:h}
developer=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
swiftc="$developer/Toolchains/XcodeDefault.xctoolchain/usr/bin/swiftc"
sdk="$developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX27.0.sdk"
build="$root/.build/ipados-store-purchase-host"
header="$root/ipados/Sources/SuperconnectIPadCoreFFI/include/SuperconnectIPadCoreFFI.h"
case "$(uname -m)" in
  arm64) target=aarch64-apple-darwin ;;
  x86_64) target=x86_64-apple-darwin ;;
  *) print -u2 'ipados_store_purchase_host_arch_unsupported'; exit 73 ;;
esac

[[ -x "$swiftc" && -d "$sdk" ]] || {
  print -u2 'ipados_store_purchase_toolchain_missing'
  exit 73
}
mkdir -p "$build/module-cache"
CLANG_MODULE_CACHE_PATH="$build/module-cache" "$swiftc" \
  -swift-version 6 -warnings-as-errors -strict-concurrency=complete -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" -sdk "$sdk" \
  -module-cache-path "$build/module-cache" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialStrictJSON.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStorePurchaseCoordinator.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStoreReferenceHTTPTransport.swift" \
  "$root/ipados/Tests/IPadStorePurchaseCheck.swift" \
  -o "$build/check"
"$build/check"

vector="$build/ipad-exchange.json"
CARGO_TARGET_DIR="$build/license-cargo" "$root/tools/with-rust-toolchain.sh" cargo run \
  --quiet --locked --manifest-path "$root/services/licensing/Cargo.toml" \
  --example generate_exchange_vector -- --audience com.superconnect.ipad > "$vector"
commercial_root="$build/commercial"
SC_COMMERCIAL_FFI_OUTPUT_ROOT="$commercial_root" \
SC_COMMERCIAL_CARGO_TARGET_DIR="$build/commercial-cargo" \
  "$root/tools/build-commercial-ffi.sh" --target "$target" >/dev/null
commercial="$commercial_root/$target/ffi-release/libsuperconnect_commercial.a"
mkdir -p "$build/grant-module-cache"
CLANG_MODULE_CACHE_PATH="$build/grant-module-cache" "$swiftc" \
  -swift-version 6 -warnings-as-errors -strict-concurrency=complete -parse-as-library \
  -target "$(uname -m)-apple-macos13.0" -sdk "$sdk" \
  -module-cache-path "$build/grant-module-cache" -import-objc-header "$header" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialStrictJSON.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStorePurchaseCoordinator.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseConfiguration.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadStoreReferenceHTTPTransport.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseHTTPTransport.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceProof.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialDeviceKeyStore.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantCache.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseServiceWire.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialGrantVerifier.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialAccessRuntime.swift" \
  "$root/ipados/Sources/SuperconnectIPadAdapter/IPadCommercialLicenseExchange.swift" \
  "$root/ipados/Tests/IPadCommercialGrantExchangeCheck.swift" \
  -Xlinker -force_load -Xlinker "$commercial" \
  -Xlinker -u -Xlinker _sc_commercial_grant_verify_v1 \
  -o "$build/grant-check"
"$build/grant-check" "$vector"
