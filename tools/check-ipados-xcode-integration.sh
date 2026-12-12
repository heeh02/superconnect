#!/bin/zsh
# Compile and link the iPad target against a canonical fixed-source Rust iOS archive and receipt.
# This proves Xcode project integration; signing and App Store export remain separate gates.
set -euo pipefail

root=${0:A:h:h}
developer=${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}
xcodebuild="$developer/usr/bin/xcodebuild"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sc-ipados-xcode-integration.XXXXXX")
trap 'rm -rf "$tmp"' EXIT
core_output="$tmp/core-output"
core_target=aarch64-apple-ios
core_profile=ffi-release
archive="$core_output/$core_target/$core_profile/libsuperconnect_core.a"
receipt="$core_output/$core_target/$core_profile/core-ffi-receipt-v1.json"
abi_manifest="$core_output/$core_target/$core_profile/core-abi-manifest-v1.json"
derived="$tmp/DerivedData"

[[ -x "$xcodebuild" ]] || {
  print -u2 'ipados_xcode_integration_missing_toolchain'; exit 1
}

SC_CORE_FFI_OUTPUT_ROOT="$core_output" \
SC_CORE_CARGO_TARGET_DIR="$root/.build/ipados-xcode-integration-cargo" \
  "$root/tools/build-core-ffi.sh" --target aarch64-apple-ios --profile ffi-release --variant full
[[ -s "$archive" && -s "$receipt" && -s "$abi_manifest" ]] || {
  print -u2 'ipados_xcode_integration_missing_canonical_core_artifacts'; exit 1
}

export DEVELOPER_DIR="$developer"
export CLANG_MODULE_CACHE_PATH="$tmp/clang-module-cache"
export SC_IPADOS_CORE_ARCHIVE="$archive"
export SC_IPADOS_CORE_RECEIPT="$receipt"
export SC_IPADOS_CORE_ABI_MANIFEST="$abi_manifest"
"$xcodebuild" build -quiet -project "$root/ipados/SuperconnectIPad.xcodeproj" \
  -scheme SuperconnectIPad -configuration Release -sdk iphoneos \
  -destination 'generic/platform=iOS' -derivedDataPath "$derived" \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= \
  ONLY_ACTIVE_ARCH=YES ARCHS=arm64 CURRENT_ARCH=arm64

app="$derived/Build/Products/Release-iphoneos/SuperconnectIPad.app"
[[ -d "$app" && -x "$app/SuperconnectIPad" ]] || {
  print -u2 'ipados_xcode_integration_missing_unsigned_app'; exit 1
}
binary_description=$(file "$app/SuperconnectIPad")
[[ "$binary_description" == *'Mach-O 64-bit executable arm64'* ]] || {
  print -u2 'ipados_xcode_integration_wrong_binary_architecture'; exit 1
}
symbols="$tmp/app-global-symbols.txt"
nm -g "$app/SuperconnectIPad" > "$symbols"
grep -q ' _sc_ipados_standard_composition_v1$' "$symbols"
print 'ipados_xcode_unsigned_canonical_integration_ok'
