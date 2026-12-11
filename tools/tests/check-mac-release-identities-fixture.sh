#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
CHECKER="$ROOT/tools/check-mac-release-identities.sh"
DRIVER="$ROOT/tools/tests/fixtures/check_mac_release_identities_fixture_driver.zsh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-standard-identity.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
source "$ROOT/mac/app/product-identities.conf"

fail() { print -u2 -- "$1"; exit 1; }
expect_failure() {
  local diagnostic="$1"; shift
  if "$@" >"$TMP/failure.log" 2>&1; then
    fail "mac_identity_fixture_expected_failure: $diagnostic"
  fi
  grep -Fq -- "$diagnostic" "$TMP/failure.log" || {
    sed -n '1,120p' "$TMP/failure.log" >&2
    fail "mac_identity_fixture_missing_diagnostic: $diagnostic"
  }
}

FAKE_CODESIGN="$TMP/codesign"
cat > "$FAKE_CODESIGN" <<'ZSH'
#!/bin/zsh
set -euo pipefail
app="${@[-1]}"
case "$1 $2" in
  '--verify --deep') [[ ! -f "$app/Contents/.verify-fail" ]] ;;
  '-d --verbose=4')
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
    print -u2 -- "Identifier=$id"
    print -u2 -- "Signature=$(cat "$app/Contents/.signature-kind" 2>/dev/null || print adhoc)"
    print -u2 -- "TeamIdentifier=$(cat "$app/Contents/.team" 2>/dev/null || print 'not set')"
    ;;
  '-d -r-')
    id="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")"
    if [[ -f "$app/Contents/.apple-requirement" ]]; then
      print -u2 -- "designated => anchor apple generic and identifier \"$id\""
    else
      print -u2 -- "designated => identifier \"$id\""
    fi
    ;;
  '-d --entitlements')
    if [[ -f "$app/Contents/.entitlements.plist" ]]; then
      cat "$app/Contents/.entitlements.plist"
    else
      print -r -- '<?xml version="1.0"?><plist version="1.0"><dict/></plist>'
    fi
    ;;
  '-d --extract-certificates')
    cp "$app/Contents/.leaf-cert" ./codesign0
    ;;
  *) print -u2 -- "unexpected codesign: $*"; exit 70 ;;
esac
ZSH
chmod +x "$FAKE_CODESIGN"

FAKE_SECURITY="$TMP/security"
cat > "$FAKE_SECURITY" <<'ZSH'
#!/bin/zsh
set -euo pipefail
[[ "$1 $2 $3" == 'cms -D -i' && $# == 4 ]] || exit 70
cat "$4"
ZSH
chmod +x "$FAKE_SECURITY"

FAKE_NM="$TMP/xcrun"
cat > "$FAKE_NM" <<'ZSH'
#!/bin/zsh
set -euo pipefail
[[ "$1" == nm && "$2" == -gjU && $# == 3 ]] || exit 70
app="${3:h:h:h}"
symbols=(
  _sc_mac_rust_wire_active_marker _sc_mac_core_abi_observer_write_file_v1
  _sc_core_abi_identity_v1 _sc_input_encode_v1 _sc_input_decode_v1
  _sc_input_sequenced_encode_v1 _sc_input_sequenced_decode_v1
  _sc_capability_intent_wire_encode_v2 _sc_capability_intent_wire_decode_v2
  _sc_capability_intent_profile_wire_encode_v2 _sc_capability_intent_profile_wire_decode_v2
  _sc_record_context_derive_v1 _sc_record_sealer_new_v1 _sc_record_sealer_free_v1
  _sc_record_opener_new_v1 _sc_record_opener_free_v1 _sc_record_seal_v1 _sc_record_open_v1
  _sc_mac_standard_composition_v1
)
if [[ -f "$app/Contents/.missing-symbol" ]]; then
  missing="$(<"$app/Contents/.missing-symbol")"
  symbols=("${(@)symbols:#$missing}")
fi
[[ ! -f "$app/Contents/.core-test-leak" ]] || symbols+=( _sc_core_test_panic_v1 )
[[ ! -f "$app/Contents/.runtime-sdk" ]] || symbols+=( _sc_commercial_sdk_abi_version_v1 )
print -l -- "${symbols[@]}"
ZSH
chmod +x "$FAKE_NM"

FAKE_BEHAVIOR="$TMP/behavior"
cat > "$FAKE_BEHAVIOR" <<'ZSH'
#!/bin/zsh
set -euo pipefail
[[ $# == 2 && -x "$1" && ( "$2" == arm64 || "$2" == x86_64 ) ]]
ZSH
chmod +x "$FAKE_BEHAVIOR"

make_app() {
  local parent="$1" name="${2:-$SC_MAC_STANDARD_APP_NAME}"
  local app="$parent/$name.app"
  mkdir -p "$app/Contents/MacOS"
  cp "$ROOT/mac/app/Info.plist" "$app/Contents/Info.plist"
  plutil -replace CFBundleName -string "$SC_MAC_STANDARD_APP_NAME" "$app/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string "$SC_MAC_STANDARD_DISPLAY_NAME" "$app/Contents/Info.plist"
  plutil -replace CFBundleExecutable -string "$SC_MAC_STANDARD_EXECUTABLE_NAME" "$app/Contents/Info.plist"
  plutil -replace CFBundleIdentifier -string "$SC_MAC_STANDARD_BUNDLE_ID" "$app/Contents/Info.plist"
  plutil -replace CFBundleShortVersionString -string "$SC_MAC_RELEASE_SHORT_VERSION" "$app/Contents/Info.plist"
  plutil -replace CFBundleVersion -string "$SC_MAC_RELEASE_BUILD_VERSION" "$app/Contents/Info.plist"
  plutil -replace SuperconnectEdition -string standard "$app/Contents/Info.plist"
  plutil -replace SuperconnectKeychainSharingMode -string product-isolated "$app/Contents/Info.plist"
  plutil -remove SuperconnectSharedKeychainAccessGroup \
    "$app/Contents/Info.plist" >/dev/null 2>&1 || true
  print -r -- '#!/bin/sh
exit 0' > "$app/Contents/MacOS/$SC_MAC_STANDARD_EXECUTABLE_NAME"
  chmod +x "$app/Contents/MacOS/$SC_MAC_STANDARD_EXECUTABLE_NAME"
  print -rn -- "$app"
}

run_checker() { "$DRIVER" "$FAKE_CODESIGN" "$FAKE_SECURITY" "$FAKE_NM" "$FAKE_BEHAVIOR" "$@"; }
APP="$(make_app "$TMP/canonical")"
run_checker --single "$APP" standard | grep -Fq 'standard identity/signature verified'

RUNTIME_APP="$(make_app "$TMP/runtime")"
touch "$RUNTIME_APP/Contents/.runtime-sdk" "$RUNTIME_APP/Contents/.apple-requirement"
print -rn -- cms > "$RUNTIME_APP/Contents/.signature-kind"
print -rn -- TEAM123456 > "$RUNTIME_APP/Contents/.team"
print -rn -- fixture-leaf-certificate > "$RUNTIME_APP/Contents/.leaf-cert"
cat > "$RUNTIME_APP/Contents/.entitlements.plist" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict>
<key>com.apple.application-identifier</key><string>TEAM123456.com.superconnect.mac</string>
<key>com.apple.developer.team-identifier</key><string>TEAM123456</string>
</dict></plist>
PLIST
cat > "$RUNTIME_APP/Contents/embedded.provisionprofile" <<'PLIST'
<?xml version="1.0"?><plist version="1.0"><dict>
<key>TeamIdentifier</key><array><string>TEAM123456</string></array>
<key>ApplicationIdentifierPrefix</key><array><string>TEAM123456</string></array>
<key>Platform</key><array><string>OSX</string></array>
<key>ExpirationDate</key><date>2099-01-01T00:00:00Z</date>
<key>Entitlements</key><dict>
<key>com.apple.application-identifier</key><string>TEAM123456.com.superconnect.mac</string>
<key>com.apple.developer.team-identifier</key><string>TEAM123456</string>
</dict>
<key>DeveloperCertificates</key><array><data>Zml4dHVyZS1sZWFmLWNlcnRpZmljYXRl</data></array>
</dict></plist>
PLIST
run_checker --single "$RUNTIME_APP" standard | grep -Fq 'standard identity/signature verified'
cp "$RUNTIME_APP/Contents/embedded.provisionprofile" "$TMP/runtime-profile.plist"
cp "$RUNTIME_APP/Contents/.entitlements.plist" "$TMP/runtime-entitlements.plist"
rm "$RUNTIME_APP/Contents/embedded.provisionprofile"
expect_failure 'mac_standard_runtime_provisioning_profile_missing_or_unsafe' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
sed -i '' 's/TEAM123456.com.superconnect.mac/TEAM123456.com.superconnect.other/' \
  "$RUNTIME_APP/Contents/.entitlements.plist"
expect_failure 'mac_standard_runtime_application_identifier_mismatch' \
  run_checker --single "$RUNTIME_APP" standard
sed -i '' 's/TEAM123456.com.superconnect.other/TEAM123456.com.superconnect.mac/' \
  "$RUNTIME_APP/Contents/.entitlements.plist"
print -rn -- wrong-leaf-certificate > "$RUNTIME_APP/Contents/.leaf-cert"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard
print -rn -- fixture-leaf-certificate > "$RUNTIME_APP/Contents/.leaf-cert"
sed -i '' 's#</dict></plist>#<key>keychain-access-groups</key><array><string>TEAM123456.shared</string></array></dict></plist>#' \
  "$RUNTIME_APP/Contents/.entitlements.plist"
expect_failure 'mac_standard_product_isolated_has_keychain_access_groups' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
cp "$TMP/runtime-entitlements.plist" "$RUNTIME_APP/Contents/.entitlements.plist"
sed -i '' 's#</dict></plist>#<key>com.apple.security.application-groups</key><array><string>group.fixture</string></array></dict></plist>#' \
  "$RUNTIME_APP/Contents/.entitlements.plist"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-entitlements.plist" "$RUNTIME_APP/Contents/.entitlements.plist"
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
sed -i '' 's/<string>OSX<\/string>/<string>iOS<\/string>/' \
  "$RUNTIME_APP/Contents/embedded.provisionprofile"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
sed -i '' 's/2099-01-01/2000-01-01/' "$RUNTIME_APP/Contents/embedded.provisionprofile"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
sed -i '' \
  's#<key>com.apple.developer.team-identifier</key><string>TEAM123456</string>#<key>com.apple.developer.team-identifier</key><string>OTHERTEAM1</string>#' \
  "$RUNTIME_APP/Contents/embedded.provisionprofile"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard
cp "$TMP/runtime-profile.plist" "$RUNTIME_APP/Contents/embedded.provisionprofile"
sed -i '' \
  's#<key>DeveloperCertificates</key><array><data>[^<]*</data></array>#<key>DeveloperCertificates</key><array></array>#' \
  "$RUNTIME_APP/Contents/embedded.provisionprofile"
expect_failure 'mac_standard_runtime_provisioning_profile_invalid_or_mismatched' \
  run_checker --single "$RUNTIME_APP" standard

BOUND="$(make_app "$TMP/bound" "superconnect-standard-aaaaaaaa")"
run_checker --single-bound "$BOUND" standard | grep -Fq 'standard identity/signature verified'
expect_failure 'mac_standard_app_path_mismatch' run_checker --single "$BOUND" standard
expect_failure 'mac_release_single_rejects_nonproduct_edition: free' \
  run_checker --single "$APP" free

print -rn -- _sc_record_open_v1 > "$APP/Contents/.missing-symbol"
expect_failure 'mac_standard_canonical_rust_symbol_missing: _sc_record_open_v1' \
  run_checker --single "$APP" standard
rm "$APP/Contents/.missing-symbol"
touch "$APP/Contents/.core-test-leak"
expect_failure 'mac_standard_test_only_core_symbol_leaked' run_checker --single "$APP" standard
rm "$APP/Contents/.core-test-leak"
plutil -replace SuperconnectEdition -string vip "$APP/Contents/Info.plist"
expect_failure 'mac_standard_SuperconnectEdition_mismatch' run_checker --single "$APP" standard

expect_failure 'mac_identity_gate_tool_override_forbidden: SC_CODESIGN_BIN' \
  env SC_CODESIGN_BIN="$FAKE_CODESIGN" "$CHECKER" --single "$APP" standard
[[ -x "$ROOT/mac/build-standard-app.sh" ]] || fail mac_standard_build_wrapper_missing
for retired in build-free-app.sh build-vip-app.sh build-release-pair.sh; do
  [[ ! -e "$ROOT/mac/$retired" ]] || fail "mac_retired_build_wrapper_present: $retired"
done
expect_failure 'error: SC_MAC_GUI_COMPOSITION must be standard' \
  env SC_MAC_GUI_COMPOSITION=free "$ROOT/mac/build-app.sh"
help="$($ROOT/mac/build-app.sh --help)"
grep -Fq -- '--edition standard' <<< "$help" || fail mac_standard_build_help_missing
grep -Fq 'check-mac-release-identities.sh" --single "$APP" standard' "$ROOT/mac/build-app.sh" || \
  fail mac_standard_build_bypasses_identity_gate

print -- 'ok: one Mac Standard identity, canonical Rust/record symbols, and bound-copy mode verified'
