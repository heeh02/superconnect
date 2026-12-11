#!/bin/zsh
# Toolchain authority: release/TOOLCHAINS.lock.json
# Build the isolated payment-free maintainer test app. This is not the Standard product wrapper.
set -euo pipefail
cd "$(dirname "$0")"
ROOT="$(cd .. && pwd)"
TOOLCHAIN_LOCK="$ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'vivo_root_toolchain_lock_missing_or_unsafe'; exit 1
}
TARGET="aarch64-apple-darwin"
PROFILE="ffi-release"
CORE_FFI_LIBRARY_PATH="$ROOT/.build/core-ffi/$TARGET/$PROFILE"
COMMERCIAL_FFI_LIBRARY_PATH="$ROOT/.build/commercial-ffi/$TARGET/$PROFILE"
OUTPUT_APP="$ROOT/.build/vivo-root/superconnect_root.app"
BUILD_FLAGS=(-Xswiftc -DSC_INTERNAL_ROOT_TEST_ACCESS)
ROOT_SIGNING_IDENTITY="${SC_MAC_ROOT_CODESIGN_IDENTITY:-}"

[[ "$ROOT_SIGNING_IDENTITY" =~ '^[0-9A-Fa-f]{40}$' ]] || {
  print -u2 -- 'vivo_root_apple_development_identity_fingerprint_required'
  exit 1
}
ROOT_SIGNING_IDENTITY="$(print -r -- "$ROOT_SIGNING_IDENTITY" | tr '[:lower:]' '[:upper:]')"

[[ -f "$CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a" && ! -L "$CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a" ]] || {
  print -u2 -- "vivo_root_core_ffi_missing:$CORE_FFI_LIBRARY_PATH/libsuperconnect_core.a"
  exit 1
}
[[ -f "$COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a" && ! -L "$COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a" ]] || {
  print -u2 -- "vivo_root_commercial_ffi_missing:$COMMERCIAL_FFI_LIBRARY_PATH/libsuperconnect_commercial.a"
  exit 1
}
[[ -f "$ROOT/mac/app/internal-root-Info.plist" && ! -L "$ROOT/mac/app/internal-root-Info.plist" ]] || {
  print -u2 -- 'vivo_root_info_plist_missing'
  exit 1
}
[[ -z "$(git -C "$ROOT" status --porcelain --untracked-files=all)" ]] || {
  print -u2 -- 'vivo_root_source_must_be_clean'
  exit 1
}

export SC_MAC_GUI_COMPOSITION=standard
export SC_MAC_CORE_FFI_LIBRARY_PATH="$CORE_FFI_LIBRARY_PATH"
export SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH="$COMMERCIAL_FFI_LIBRARY_PATH"
"$ROOT/tools/with-apple-toolchain.sh" xcrun swift build --disable-sandbox -c release --arch arm64 --product superconnect-app-standard "${BUILD_FLAGS[@]}"
BIN_PATH="$("$ROOT/tools/with-apple-toolchain.sh" xcrun swift build --disable-sandbox -c release --arch arm64 --product superconnect-app-standard --show-bin-path "${BUILD_FLAGS[@]}")"
PRODUCT_BINARY="$BIN_PATH/superconnect-app-standard"
[[ -f "$PRODUCT_BINARY" && ! -L "$PRODUCT_BINARY" ]] || {
  print -u2 -- "vivo_root_product_binary_missing:$PRODUCT_BINARY"
  exit 1
}

rm -rf -- "$OUTPUT_APP"
mkdir -p "$OUTPUT_APP/Contents/MacOS" "$OUTPUT_APP/Contents/Resources"
cp "$PRODUCT_BINARY" "$OUTPUT_APP/Contents/MacOS/superconnect_root"
cp "$ROOT/mac/app/internal-root-Info.plist" "$OUTPUT_APP/Contents/Info.plist"
cp "$ROOT/mac/app/AppIcon.icns" "$OUTPUT_APP/Contents/Resources/AppIcon.icns"
BUILD_COMMIT="$(git -C "$ROOT" rev-parse --verify HEAD)"
[[ "$BUILD_COMMIT" =~ ^[0-9a-f]{40}$ ]] || {
  print -u2 -- 'vivo_root_source_sha_invalid'
  exit 1
}
plutil -insert SuperconnectBuildGitCommit -string "$BUILD_COMMIT" "$OUTPUT_APP/Contents/Info.plist"
plutil -insert SuperconnectBuildGitDirty -bool false "$OUTPUT_APP/Contents/Info.plist"
plutil -insert SuperconnectSigningMode -string apple-team "$OUTPUT_APP/Contents/Info.plist"
plutil -insert SuperconnectSigningCertificateSHA1 -string "$ROOT_SIGNING_IDENTITY" \
  "$OUTPUT_APP/Contents/Info.plist"
codesign --force --deep --sign "$ROOT_SIGNING_IDENTITY" "$OUTPUT_APP"
codesign --verify --deep --strict --verbose=2 "$OUTPUT_APP"
SIGNATURE_DETAILS="$(codesign -dvvv "$OUTPUT_APP" 2>&1)"
print -r -- "$SIGNATURE_DETAILS" | grep -Eq '^Authority=Apple Development: ' || {
  print -u2 -- 'vivo_root_apple_development_signature_required'
  exit 1
}
print -r -- "$SIGNATURE_DETAILS" | grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' || {
  print -u2 -- 'vivo_root_team_identifier_missing'
  exit 1
}
print -r -- "$SIGNATURE_DETAILS" | grep -Eq '^Identifier=com\.superconnect\.root$' || {
  print -u2 -- 'vivo_root_bundle_identifier_mismatch'
  exit 1
}
[[ "$(plutil -extract SuperconnectSigningMode raw -o - "$OUTPUT_APP/Contents/Info.plist")" == 'apple-team' ]] || {
  print -u2 -- 'vivo_root_signing_mode_metadata_mismatch'
  exit 1
}
[[ "$(plutil -extract SuperconnectSigningCertificateSHA1 raw -o - \
  "$OUTPUT_APP/Contents/Info.plist")" == "$ROOT_SIGNING_IDENTITY" ]] || {
  print -u2 -- 'vivo_root_signing_certificate_metadata_mismatch'
  exit 1
}
CERT_DIR="$(mktemp -d "${TMPDIR:-/tmp}/superconnect-root-cert.XXXXXX")"
trap '[[ -d "$CERT_DIR" && ! -L "$CERT_DIR" ]] && rm -rf "$CERT_DIR"' EXIT
(cd "$CERT_DIR" && codesign -d --extract-certificates "$OUTPUT_APP" >/dev/null 2>&1)
[[ -f "$CERT_DIR/codesign0" && ! -L "$CERT_DIR/codesign0" ]] || {
  print -u2 -- 'vivo_root_signing_certificate_missing'
  exit 1
}
[[ "$(shasum -a 1 "$CERT_DIR/codesign0" | awk '{print toupper($1)}')" == "$ROOT_SIGNING_IDENTITY" ]] || {
  print -u2 -- 'vivo_root_signing_certificate_fingerprint_mismatch'
  exit 1
}
plutil -p "$OUTPUT_APP/Contents/Info.plist" | sed -n '1,180p'
print -r -- "$SIGNATURE_DETAILS" | sed -n '1,100p'
print -r -- "vivo_root_app=$OUTPUT_APP"
shasum -a 256 "$OUTPUT_APP/Contents/MacOS/superconnect_root"
