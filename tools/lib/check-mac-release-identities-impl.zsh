# Shared implementation for the production wrapper and the explicit test-only driver. Callers must
# bind every tool and the architecture before sourcing this file; this implementation never reads
# an SC_* tool override or selects fixture behavior.
set -euo pipefail

for required_name in ROOT PLIST_BUDDY CODESIGN SECURITY PYTHON BEHAVIOR_CHECKER \
  BEHAVIOR_ARCHITECTURE; do
  [[ -n "${(P)required_name:-}" ]] || {
    print -u2 -- "mac_identity_gate_impl_binding_missing: $required_name"
    exit 70
  }
done
(( ${#SYMBOL_INSPECTOR[@]} >= 2 )) || {
  print -u2 -- "mac_identity_gate_impl_binding_missing: SYMBOL_INSPECTOR"
  exit 70
}
source "$ROOT/mac/app/product-identities.conf"
WORK="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sc-mac-identity.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
REQUIRE_CANONICAL_PATH=1

fail() {
  print -u2 -- "$1"
  exit 1
}

usage() {
  print -u2 -- "usage: $0 (--single|--single-bound) APP standard"
  exit 64
}

for executable in "$PLIST_BUDDY" "$CODESIGN" "$SECURITY" "$PYTHON" "$BEHAVIOR_CHECKER" \
  "${SYMBOL_INSPECTOR[1]}"; do
  [[ -x "$executable" ]] || fail "mac_identity_gate_executable_missing: $executable"
done

plist_value() {
  "$PLIST_BUDDY" -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null
}

plist_optional() {
  "$PLIST_BUDDY" -c "Print :$2" "$1/Contents/Info.plist" 2>/dev/null || true
}

load_expected() {
  local edition="$1"
  case "$edition" in
    standard)
      EXPECTED_APP_NAME="$SC_MAC_STANDARD_APP_NAME"
      EXPECTED_DISPLAY_NAME="$SC_MAC_STANDARD_DISPLAY_NAME"
      EXPECTED_EXECUTABLE_NAME="$SC_MAC_STANDARD_EXECUTABLE_NAME"
      EXPECTED_BUNDLE_ID="$SC_MAC_STANDARD_BUNDLE_ID"
      ;;
    *) fail "mac_product_edition_unknown: $edition" ;;
  esac
}

expect_plist() {
  local app="$1" edition="$2" key="$3" expected="$4" actual
  actual="$(plist_optional "$app" "$key")"
  [[ "$actual" == "$expected" ]] || \
    fail "mac_${edition}_${key}_mismatch: expected=$expected actual=${actual:-<missing>}"
}

entitlement_value() {
  local plist="$1" key="$2"
  "$PYTHON" - "$plist" "$key" <<'PY'
import json
import plistlib
import sys

path, key = sys.argv[1:]
raw = open(path, "rb").read()
payload = plistlib.loads(raw) if raw.strip() else {}
if not isinstance(payload, dict):
    raise SystemExit("entitlements root is not a dictionary")
if key == "groups":
    groups = payload.get("keychain-access-groups", [])
    if not isinstance(groups, list) or any(not isinstance(group, str) for group in groups):
        raise SystemExit("keychain-access-groups is not a string array")
    if len(groups) != len(set(groups)):
        raise SystemExit("keychain-access-groups contains duplicates")
    print(json.dumps(sorted(groups), separators=(",", ":")))
elif key == "team":
    team = payload.get("com.apple.developer.team-identifier", "")
    if not isinstance(team, str):
        raise SystemExit("team entitlement is not a string")
    print(team)
elif key == "application-identifier":
    app_identifier = payload.get("com.apple.application-identifier", "")
    if not isinstance(app_identifier, str):
        raise SystemExit("application identifier entitlement is not a string")
    print(app_identifier)
else:
    raise SystemExit("unknown entitlement field")
PY
}

groups_contain() {
  "$PYTHON" - "$1" "$2" <<'PY'
import json
import sys
raise SystemExit(0 if sys.argv[2] in json.loads(sys.argv[1]) else 1)
PY
}

validate_runtime_profile() {
  local app="$1" edition="$2" key="$3" mode="$4" team="$5"
  local profile="$app/Contents/embedded.provisionprofile"
  local certificate_dir="$WORK/$edition.runtime-certificates"
  /bin/mkdir "$certificate_dir"
  (cd "$certificate_dir" && "$CODESIGN" -d --extract-certificates "$app") \
    >"$WORK/$edition.runtime-leaf.stdout" 2>"$WORK/$edition.runtime-leaf.stderr" || \
    fail "mac_${edition}_runtime_signer_leaf_unavailable"
  [[ -f "$certificate_dir/codesign0" && ! -L "$certificate_dir/codesign0" ]] || \
    fail "mac_${edition}_runtime_signer_leaf_missing_or_unsafe"
  "$SECURITY" cms -D -i "$profile" 2>/dev/null | \
    "$PYTHON" "$ROOT/tools/check-mac-runtime-signing.py" \
      --entitlements "$WORK/$key.entitlements.plist" \
      --bundle-id "$EXPECTED_BUNDLE_ID" --keychain-mode "$mode" \
      --expected-team "$team" --leaf-certificate "$certificate_dir/codesign0" || \
    fail "mac_${edition}_runtime_provisioning_profile_invalid_or_mismatched"
}

inspect_signature() {
  local app="$1" edition="$2" key="$3"
  local signature_log="$WORK/$key.signature"
  local requirement_log="$WORK/$key.requirement"
  local entitlement_plist="$WORK/$key.entitlements.plist"
  local entitlement_error="$WORK/$key.entitlements.stderr"

  "$CODESIGN" --verify --deep --strict "$app" >"$WORK/$key.verify" 2>&1 || \
    fail "mac_${edition}_codesign_verify_failed"
  "$CODESIGN" -d --verbose=4 "$app" >"$signature_log" 2>&1 || \
    fail "mac_${edition}_codesign_details_unavailable"
  "$CODESIGN" -d -r- "$app" >"$requirement_log" 2>&1 || \
    fail "mac_${edition}_designated_requirement_unavailable"
  grep -Fq 'designated =>' "$requirement_log" || \
    fail "mac_${edition}_designated_requirement_missing"
  "$CODESIGN" -d --entitlements :- "$app" >"$entitlement_plist" \
    2>"$entitlement_error" || fail "mac_${edition}_entitlements_unavailable"

  local signed_identifier signature team groups_json entitlement_team entitlement_app_identifier
  signed_identifier="$(awk -F= '$1 == "Identifier" {print substr($0, index($0, "=") + 1); exit}' "$signature_log")"
  signature="$(awk -F= '$1 == "Signature" {print substr($0, index($0, "=") + 1); exit}' "$signature_log")"
  if [[ -z "$signature" ]] && grep -Eq '^Signature size=[1-9][0-9]*' "$signature_log"; then
    signature=cms
  fi
  team="$(awk -F= '$1 == "TeamIdentifier" {print substr($0, index($0, "=") + 1); exit}' "$signature_log")"
  [[ "$signed_identifier" == "$EXPECTED_BUNDLE_ID" ]] || \
    fail "mac_${edition}_signed_identifier_mismatch: expected=$EXPECTED_BUNDLE_ID actual=${signed_identifier:-<missing>}"
  [[ -n "$signature" ]] || fail "mac_${edition}_signature_kind_missing"
  if [[ "$signature" != adhoc ]]; then
    grep -Fq "$EXPECTED_BUNDLE_ID" "$requirement_log" || \
      fail "mac_${edition}_designated_requirement_identifier_missing: $EXPECTED_BUNDLE_ID"
  fi
  groups_json="$(entitlement_value "$entitlement_plist" groups)" || \
    fail "mac_${edition}_keychain_entitlements_malformed"
  entitlement_team="$(entitlement_value "$entitlement_plist" team)" || \
    fail "mac_${edition}_team_entitlement_malformed"
  entitlement_app_identifier="$(entitlement_value "$entitlement_plist" application-identifier)" || \
    fail "mac_${edition}_application_identifier_entitlement_malformed"

  print -rn -- "$signature" > "$WORK/$key.signature-kind"
  print -rn -- "$team" > "$WORK/$key.team"
  print -rn -- "$groups_json" > "$WORK/$key.groups"
  print -rn -- "$entitlement_team" > "$WORK/$key.entitlement-team"
  print -rn -- "$entitlement_app_identifier" > "$WORK/$key.entitlement-app-identifier"
}

inspect_canonical_runtime() {
  local executable="$1" edition="$2"
  local symbols="$WORK/$edition.canonical-symbols"
  "${SYMBOL_INSPECTOR[@]}" -gjU "$executable" \
    >"$symbols" 2>"$WORK/$edition.nm.stderr" || \
    fail "mac_${edition}_canonical_symbols_unavailable"
  if grep -Fxq _sc_core_test_panic_v1 "$symbols"; then
    fail "mac_${edition}_test_only_core_symbol_leaked: _sc_core_test_panic_v1"
  fi
  local symbol
  for symbol in \
    _sc_mac_rust_wire_active_marker \
    _sc_mac_core_abi_observer_write_file_v1 \
    _sc_core_abi_identity_v1 \
    _sc_input_encode_v1 \
    _sc_input_decode_v1 \
    _sc_input_sequenced_encode_v1 \
    _sc_input_sequenced_decode_v1 \
    _sc_capability_intent_wire_encode_v2 \
    _sc_capability_intent_wire_decode_v2 \
    _sc_capability_intent_profile_wire_encode_v2 \
    _sc_capability_intent_profile_wire_decode_v2 \
    _sc_record_context_derive_v1 \
    _sc_record_sealer_new_v1 \
    _sc_record_sealer_free_v1 \
    _sc_record_opener_new_v1 \
    _sc_record_opener_free_v1 \
    _sc_record_seal_v1 \
    _sc_record_open_v1 \
    _sc_mac_standard_composition_v1; do
    grep -Fxq "$symbol" "$symbols" || \
      fail "mac_${edition}_canonical_rust_symbol_missing: $symbol"
  done
  local architecture="$BEHAVIOR_ARCHITECTURE"
  [[ "$architecture" == arm64 || "$architecture" == x86_64 ]] || \
    fail "mac_${edition}_behavior_architecture_unknown: $architecture"
  "$BEHAVIOR_CHECKER" "$executable" "$architecture" || \
    fail "mac_${edition}_canonical_behavior_probe_failed: $architecture"
}

check_one() {
  local app="$1" edition="$2" key="$3"
  [[ -d "$app/Contents/MacOS" && -f "$app/Contents/Info.plist" ]] || \
    fail "mac_${edition}_app_bundle_missing: $app"
  load_expected "$edition"
  if (( REQUIRE_CANONICAL_PATH )); then
    [[ "${app:t}" == "$EXPECTED_APP_NAME.app" ]] || \
      fail "mac_${edition}_app_path_mismatch: expected=$EXPECTED_APP_NAME.app actual=${app:t}"
  fi

  expect_plist "$app" "$edition" CFBundleName "$EXPECTED_APP_NAME"
  expect_plist "$app" "$edition" CFBundleDisplayName "$EXPECTED_DISPLAY_NAME"
  expect_plist "$app" "$edition" CFBundleExecutable "$EXPECTED_EXECUTABLE_NAME"
  expect_plist "$app" "$edition" CFBundleIdentifier "$EXPECTED_BUNDLE_ID"
  expect_plist "$app" "$edition" CFBundleShortVersionString "$SC_MAC_RELEASE_SHORT_VERSION"
  expect_plist "$app" "$edition" CFBundleVersion "$SC_MAC_RELEASE_BUILD_VERSION"
  expect_plist "$app" "$edition" SuperconnectEdition "$edition"

  [[ -x "$app/Contents/MacOS/$EXPECTED_EXECUTABLE_NAME" ]] || \
    fail "mac_${edition}_executable_missing: $EXPECTED_EXECUTABLE_NAME"
  local executable_count
  executable_count="$(find "$app/Contents/MacOS" -maxdepth 1 -type f | wc -l | tr -d ' ')"
  [[ "$executable_count" == 1 ]] || \
    fail "mac_${edition}_unexpected_main_executable_count: $executable_count"

  local mode expected_group
  mode="$(plist_optional "$app" SuperconnectKeychainSharingMode)"
  expected_group="$(plist_optional "$app" SuperconnectSharedKeychainAccessGroup)"
  [[ "$mode" == product-isolated || "$mode" == shared ]] || \
    fail "mac_${edition}_keychain_mode_invalid: ${mode:-<missing>}"
  if [[ "$mode" == product-isolated && -n "$expected_group" ]]; then
    fail "mac_${edition}_isolated_info_declares_shared_group: $expected_group"
  fi
  if [[ "$mode" == shared && -z "$expected_group" ]]; then
    fail "mac_${edition}_shared_info_group_missing"
  fi

  inspect_signature "$app" "$edition" "$key"
  print -rn -- "$mode" > "$WORK/$key.mode"
  print -rn -- "$expected_group" > "$WORK/$key.expected-group"
  local groups_json
  groups_json="$(<"$WORK/$key.groups")"
  if [[ "$mode" == product-isolated && "$groups_json" != '[]' ]]; then
    fail "mac_${edition}_product_isolated_has_keychain_access_groups"
  fi
  if [[ "$mode" == shared ]]; then
    local signature team entitlement_team
    signature="$(<"$WORK/$key.signature-kind")"
    team="$(<"$WORK/$key.team")"
    groups_json="$(<"$WORK/$key.groups")"
    entitlement_team="$(<"$WORK/$key.entitlement-team")"
    [[ "$signature" != adhoc && -n "$team" && "$team" != "not set" ]] || \
      fail "mac_${edition}_shared_mode_requires_team_signature"
    grep -Fq 'anchor apple generic' "$WORK/$key.requirement" || \
      fail "mac_${edition}_shared_mode_requires_apple_designated_requirement"
    [[ "$entitlement_team" == "$team" ]] || \
      fail "mac_${edition}_team_entitlement_mismatch: signature=$team entitlement=${entitlement_team:-<missing>}"
    groups_contain "$groups_json" "$expected_group" || \
      fail "mac_${edition}_shared_keychain_group_missing_from_signature: $expected_group"
  fi
  inspect_canonical_runtime "$app/Contents/MacOS/$EXPECTED_EXECUTABLE_NAME" "$edition"
  if [[ -e "$app/Contents/embedded.provisionprofile" ||
        -L "$app/Contents/embedded.provisionprofile" ||
        -s "$WORK/$key.entitlement-app-identifier" ]]; then
    local signature team entitlement_team entitlement_app_identifier expected_app_identifier
    signature="$(<"$WORK/$key.signature-kind")"
    team="$(<"$WORK/$key.team")"
    entitlement_team="$(<"$WORK/$key.entitlement-team")"
    entitlement_app_identifier="$(<"$WORK/$key.entitlement-app-identifier")"
    [[ "$signature" != adhoc && -n "$team" && "$team" != "not set" ]] || \
      fail "mac_${edition}_runtime_requires_apple_team_signature"
    grep -Fq 'anchor apple generic' "$WORK/$key.requirement" || \
      fail "mac_${edition}_runtime_requires_apple_designated_requirement"
    [[ "$entitlement_team" == "$team" ]] || \
      fail "mac_${edition}_runtime_team_entitlement_mismatch: signature=$team entitlement=${entitlement_team:-<missing>}"
    expected_app_identifier="$team.$EXPECTED_BUNDLE_ID"
    [[ "$entitlement_app_identifier" == "$expected_app_identifier" ]] || \
      fail "mac_${edition}_runtime_application_identifier_mismatch: expected=$expected_app_identifier actual=${entitlement_app_identifier:-<missing>}"
    [[ -f "$app/Contents/embedded.provisionprofile" &&
       ! -L "$app/Contents/embedded.provisionprofile" ]] || \
      fail "mac_${edition}_runtime_provisioning_profile_missing_or_unsafe"
    validate_runtime_profile "$app" "$edition" "$key" "$mode" "$team"
  fi
}

case "${1:-}" in
  --single|--single-bound)
    (( $# == 3 )) || usage
    [[ "$3" == standard ]] || \
      fail "mac_release_single_rejects_nonproduct_edition: $3"
    [[ "$1" == --single ]] || REQUIRE_CANONICAL_PATH=0
    check_one "$2" "$3" single
    mode="$(<"$WORK/single.mode")"
    if [[ "$mode" == product-isolated ]]; then
      print -- "ok: $3 identity/signature verified; product-isolated (no shared Keychain claim)"
    else
      print -- "ok: $3 identity/signature has the expected shared Keychain group"
    fi
    ;;
  *) usage ;;
esac
