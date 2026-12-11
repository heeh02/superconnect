#!/bin/zsh
# Build and export the single paid iPadOS Standard product. Signing material remains outside Git.
set -euo pipefail

usage() {
  print -u2 -- 'usage: build-app-store.sh <ExportOptions.plist>'
}

(( $# == 1 )) || { usage; exit 64; }
ROOT="${0:A:h:h}"
IPADOS="$ROOT/ipados"
TOOLCHAIN_LOCK="$ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'ipados_toolchain_lock_missing_or_unsafe'; exit 1
}
DEVELOPER="${DEVELOPER_DIR:-/Applications/Xcode-beta.app/Contents/Developer}"
XCODEBUILD="$DEVELOPER/usr/bin/xcodebuild"
EXPORT_OPTIONS="${1:A}"
CORE_ARCHIVE="${SC_IPADOS_CORE_ARCHIVE:?set SC_IPADOS_CORE_ARCHIVE to the canonical iOS Rust archive}"
CORE_RECEIPT="${SC_IPADOS_CORE_RECEIPT:?set SC_IPADOS_CORE_RECEIPT to its fixed-source receipt}"
CORE_ABI_MANIFEST="${SC_IPADOS_CORE_ABI_MANIFEST:-${CORE_ARCHIVE:h}/core-abi-manifest-v1.json}"
COMMERCIAL_ARCHIVE="${SC_IPADOS_COMMERCIAL_ARCHIVE:?set SC_IPADOS_COMMERCIAL_ARCHIVE to the canonical commercial verifier archive}"
TEAM="${SC_IPADOS_DEVELOPMENT_TEAM:?set SC_IPADOS_DEVELOPMENT_TEAM to the Apple team ID}"
EXPECTED_TEAM="${SC_IPADOS_EXPECTED_TEAM_ID:?set SC_IPADOS_EXPECTED_TEAM_ID to the pinned Apple team ID}"
EXPECTED_CERTIFICATE="${SC_IPADOS_EXPECTED_CERT_SHA256:?set SC_IPADOS_EXPECTED_CERT_SHA256 to the pinned Apple Distribution certificate SHA-256}"
OUTPUT="${SC_IPADOS_OUTPUT_IPA:?set SC_IPADOS_OUTPUT_IPA to the final .ipa path}"
PUBLISH_HELPER="$ROOT/tools/harmony_release_publish.py"
IDENTITY_CHECKER="$ROOT/tools/ipados_release_identity.py"
BUILD_ROOT="$ROOT/.build/ipados-app-store"
ARCHIVE="$BUILD_ROOT/SuperconnectIPad.xcarchive"
EXPORT_STAGE="$BUILD_ROOT/export"
DERIVED="$BUILD_ROOT/DerivedData"
VERIFY_STAGE="$BUILD_ROOT/verify"
PUBLISH_STAGE=''

[[ "$TEAM" == "$EXPECTED_TEAM" && "$TEAM" =~ '^[A-Z0-9]{10}$' ]] || {
  print -u2 -- 'ipados_release_team_identity_mismatch'; exit 1
}
[[ "$EXPECTED_CERTIFICATE" =~ '^[0-9a-f]{64}$' ]] || {
  print -u2 -- 'ipados_release_invalid_expected_certificate_sha256'; exit 1
}
[[ -z "$(/usr/bin/git -C "$ROOT" status --porcelain=v1 --untracked-files=all)" ]] || {
  print -u2 -- 'ipados_release_source_must_be_clean'; exit 1
}
for input in "$XCODEBUILD" "$EXPORT_OPTIONS" "$CORE_ARCHIVE" "$CORE_RECEIPT" \
  "$CORE_ABI_MANIFEST" "$COMMERCIAL_ARCHIVE" "$ROOT/tools/core_ffi_receipt.py" "$PUBLISH_HELPER" \
  "$IDENTITY_CHECKER"; do
  [[ -f "$input" && ! -L "$input" ]] || {
    print -u2 -- "ipados_release_input_missing_or_unsafe:$input"; exit 1
  }
done
[[ "${OUTPUT:e}" == ipa && ! -e "$OUTPUT" && ! -L "$OUTPUT" ]] || {
  print -u2 -- 'ipados_release_output_must_be_new_ipa'; exit 1
}
[[ -d "${OUTPUT:h}" && ! -L "${OUTPUT:h}" ]] || {
  print -u2 -- 'ipados_release_output_parent_must_be_existing_directory'; exit 1
}
method="$(plutil -extract method raw "$EXPORT_OPTIONS" 2>/dev/null || true)"
[[ "$method" == app-store-connect ]] || {
  print -u2 -- 'ipados_release_export_method_must_be_app_store_connect'; exit 1
}
[[ "$(plutil -extract teamID raw "$EXPORT_OPTIONS" 2>/dev/null || true)" == "$EXPECTED_TEAM" ]] || {
  print -u2 -- 'ipados_release_export_team_mismatch'; exit 1
}
"$ROOT/tools/build-core-ffi.sh" --verify-archive "$CORE_ARCHIVE" \
  --target aarch64-apple-ios --profile ffi-release --variant full
env -u DEVELOPER_DIR python3 "$ROOT/tools/core_ffi_receipt.py" verify \
  --receipt "$CORE_RECEIPT" --archive "$CORE_ARCHIVE" \
  --abi-manifest "$CORE_ABI_MANIFEST" \
  --target aarch64-apple-ios --profile ffi-release --variant full --require-clean
[[ ! -L "$BUILD_ROOT" ]] || { print -u2 -- 'ipados_release_build_root_is_symlink'; exit 1; }
rm -rf "$BUILD_ROOT"
mkdir -p "$BUILD_ROOT" "${OUTPUT:h}"
cleanup() {
  [[ -z "$PUBLISH_STAGE" || ! -d "$PUBLISH_STAGE" || -L "$PUBLISH_STAGE" ]] || \
    rm -rf "$PUBLISH_STAGE"
}
trap cleanup EXIT

SC_IPADOS_CORE_ARCHIVE="$CORE_ARCHIVE" SC_IPADOS_CORE_RECEIPT="$CORE_RECEIPT" \
SC_IPADOS_CORE_ABI_MANIFEST="$CORE_ABI_MANIFEST" \
SC_IPADOS_COMMERCIAL_ARCHIVE="$COMMERCIAL_ARCHIVE" DEVELOPER_DIR="$DEVELOPER" \
  "$XCODEBUILD" archive \
  -project "$IPADOS/SuperconnectIPad.xcodeproj" -scheme SuperconnectIPad \
  -configuration Release -sdk iphoneos -destination 'generic/platform=iOS' \
  -archivePath "$ARCHIVE" -derivedDataPath "$DERIVED" \
  DEVELOPMENT_TEAM="$TEAM" CODE_SIGN_STYLE=Automatic \
  -allowProvisioningUpdates

APP="$ARCHIVE/Products/Applications/SuperconnectIPad.app"
[[ -d "$APP" && ! -L "$APP" ]] || { print -u2 -- 'ipados_release_archive_missing_app'; exit 1; }
codesign --verify --deep --strict "$APP"
actual_team="$(codesign -dv --verbose=4 "$APP" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
[[ "$actual_team" == "$EXPECTED_TEAM" ]] || {
  print -u2 -- 'ipados_release_archive_signer_mismatch'; exit 1
}

DEVELOPER_DIR="$DEVELOPER" "$XCODEBUILD" -exportArchive \
  -archivePath "$ARCHIVE" -exportPath "$EXPORT_STAGE" \
  -exportOptionsPlist "$EXPORT_OPTIONS" -allowProvisioningUpdates
ipas=("$EXPORT_STAGE"/*.ipa(N))
(( ${#ipas} == 1 )) || { print -u2 -- 'ipados_release_export_requires_one_ipa'; exit 1; }
mkdir -p "$VERIFY_STAGE"
ditto -x -k "${ipas[1]}" "$VERIFY_STAGE"
exported_apps=("$VERIFY_STAGE"/Payload/*.app(N/))
(( ${#exported_apps} == 1 )) || { print -u2 -- 'ipados_release_ipa_requires_one_app'; exit 1; }
codesign --verify --deep --strict "${exported_apps[1]}"
actual_team="$(codesign -dv --verbose=4 "${exported_apps[1]}" 2>&1 | sed -n 's/^TeamIdentifier=//p')"
[[ "$actual_team" == "$EXPECTED_TEAM" ]] || {
  print -u2 -- 'ipados_release_exported_signer_mismatch'; exit 1
}
python3 "$IDENTITY_CHECKER" \
  --app "${exported_apps[1]}" \
  --expected-team-id "$EXPECTED_TEAM" \
  --expected-bundle-id com.superconnect.ipad \
  --expected-version 1.0.0 \
  --expected-build 1 \
  --expected-certificate-sha256 "$EXPECTED_CERTIFICATE"
PUBLISH_STAGE="$(mktemp -d "${OUTPUT:h}/.superconnect-ipados.publish.XXXXXX")"
chmod 0700 "$PUBLISH_STAGE"
staged="$PUBLISH_STAGE/${OUTPUT:t}"
cp "${ipas[1]}" "$staged"
chmod 0644 "$staged"
staged_sha256="$(shasum -a 256 "$staged" | awk '{print $1}')"
python3 "$PUBLISH_HELPER" publish "$staged" "$OUTPUT" >/dev/null
[[ "$(shasum -a 256 "$OUTPUT" | awk '{print $1}')" == "$staged_sha256" ]] || {
  print -u2 -- 'ipados_release_published_hash_mismatch'; exit 1
}
print -- "ipados_app_store_exported:$OUTPUT"
print -- "sha256=$staged_sha256"
