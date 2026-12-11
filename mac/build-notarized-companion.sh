#!/bin/zsh
# Toolchain authority: release/TOOLCHAINS.lock.json
# Build, Developer-ID sign, notarize, staple, re-verify and no-replace publish the Mac companion.
set -euo pipefail

HERE="${0:A:h}"
ROOT="${HERE:h}"
source "$HERE/app/product-identities.conf"

IDENTITY="${SC_MAC_DEVELOPER_ID_APPLICATION:-}"
NOTARY_PROFILE="${SC_MAC_NOTARY_KEYCHAIN_PROFILE:-}"
EXPECTED_SIGNER="${SC_MAC_EXPECTED_SIGNER_SHA256:-}"
FINAL_OUTPUT="${SC_MAC_NOTARIZED_OUTPUT:-}"
SIGN_KEYCHAIN="${SC_CODESIGN_KEYCHAIN:-}"
PUBLISH_HELPER="$ROOT/tools/harmony_release_publish.py"
IDENTITY_CHECKER="$ROOT/tools/check-mac-release-identities.sh"

fail() { print -u2 -- "$1"; exit 1; }

[[ "$IDENTITY" == 'Developer ID Application: '* && "$IDENTITY" != *$'\n'* ]] || \
  fail mac_notarized_companion_developer_id_required
[[ "$NOTARY_PROFILE" =~ '^[A-Za-z0-9._-]{1,128}$' ]] || \
  fail mac_notarized_companion_notary_profile_required
[[ "$EXPECTED_SIGNER" =~ '^[0-9a-f]{64}$' ]] || \
  fail mac_notarized_companion_expected_signer_sha256_required
[[ -n "$FINAL_OUTPUT" ]] || fail mac_notarized_companion_output_required
FINAL_OUTPUT="${FINAL_OUTPUT:A}"
[[ "${FINAL_OUTPUT:e}" == zip && ! -e "$FINAL_OUTPUT" && ! -L "$FINAL_OUTPUT" ]] || \
  fail mac_notarized_companion_output_must_be_new_zip
[[ -d "${FINAL_OUTPUT:h}" && ! -L "${FINAL_OUTPUT:h}" ]] || \
  fail mac_notarized_companion_output_parent_must_be_existing_directory

for override in SC_CODESIGN_BIN SC_SECURITY_BIN SC_DITTO_BIN SC_SPCTL_BIN \
  SC_STAPLER_BIN SC_NOTARYTOOL_BIN SC_MAC_RELEASE_PUBLISH_HELPER; do
  [[ -z "${(P)override:-}" ]] || fail "mac_notarized_companion_tool_override_forbidden:$override"
done
for tool in /usr/bin/codesign /usr/bin/security /usr/bin/ditto /usr/bin/xcrun \
  /usr/sbin/spctl /usr/bin/shasum /usr/bin/python3 "$PUBLISH_HELPER" "$IDENTITY_CHECKER"; do
  [[ -f "$tool" && ! -L "$tool" && -x "$tool" ]] || \
    fail "mac_notarized_companion_tool_missing_or_unsafe:$tool"
done
if [[ -n "$SIGN_KEYCHAIN" ]]; then
  SIGN_KEYCHAIN="${SIGN_KEYCHAIN:A}"
  [[ -f "$SIGN_KEYCHAIN" && ! -L "$SIGN_KEYCHAIN" ]] || \
    fail mac_notarized_companion_signing_keychain_must_be_regular
fi
[[ -z "$(/usr/bin/git -C "$ROOT" status --porcelain=v1 --untracked-files=all)" ]] || \
  fail mac_notarized_companion_source_must_be_clean

WORK="$(/usr/bin/mktemp -d "${FINAL_OUTPUT:h}/.superconnect-mac-notary.XXXXXX")"
cleanup() {
  local status=$?
  trap - EXIT INT TERM
  [[ ! -d "$WORK" || -L "$WORK" ]] || /bin/rm -rf "$WORK"
  exit $status
}
trap cleanup EXIT INT TERM
/bin/chmod 0700 "$WORK"
APP="$WORK/$SC_MAC_STANDARD_APP_NAME.app"
UPLOAD="$APP.zip"
NOTARY_RESULT="$WORK/notary-result.json"
FINAL_STAGE="$WORK/${FINAL_OUTPUT:t}"

verify_signer_pin() {
  local app="$1" cert_dir actual
  cert_dir="$(/usr/bin/mktemp -d "$WORK/certificate.XXXXXX")"
  (cd "$cert_dir" && /usr/bin/codesign -d --extract-certificates "$app")
  [[ -f "$cert_dir/codesign0" && ! -L "$cert_dir/codesign0" ]] || \
    fail mac_notarized_companion_leaf_certificate_missing
  actual="$(/usr/bin/shasum -a 256 "$cert_dir/codesign0" | /usr/bin/awk '{print $1}')"
  /bin/rm -rf "$cert_dir"
  [[ "$actual" == "$EXPECTED_SIGNER" ]] || \
    fail mac_notarized_companion_signer_sha256_mismatch
}

verify_notarized_app() {
  local app="$1" details
  [[ -d "$app" && ! -L "$app" ]] || fail mac_notarized_companion_app_missing_or_unsafe
  /usr/bin/codesign --verify --deep --strict "$app"
  details="$(/usr/bin/codesign -d --verbose=4 "$app" 2>&1)"
  print -r -- "$details" | /usr/bin/grep -Fqx "Authority=$IDENTITY" || \
    fail mac_notarized_companion_developer_id_authority_mismatch
  print -r -- "$details" | /usr/bin/grep -Eq '^TeamIdentifier=[A-Z0-9]{10}$' || \
    fail mac_notarized_companion_team_identifier_missing
  print -r -- "$details" | /usr/bin/grep -Eq '^CodeDirectory .*flags=.*\(runtime\)' || \
    fail mac_notarized_companion_hardened_runtime_missing
  print -r -- "$details" | /usr/bin/grep -Eq '^Timestamp=.+' || \
    fail mac_notarized_companion_secure_timestamp_missing
  verify_signer_pin "$app"
  "$IDENTITY_CHECKER" --single "$app" standard >/dev/null
  /usr/bin/xcrun stapler validate "$app"
  /usr/sbin/spctl --assess --type execute --verbose=4 "$app"
}

BUILD_ENV=(
  SC_APP_PATH="$APP"
  SC_CODESIGN_IDENTITY="$IDENTITY"
  SC_MAC_EXPECTED_SIGNER_SHA256="$EXPECTED_SIGNER"
  SC_KEYCHAIN_SHARING_MODE=product-isolated
)
[[ -z "$SIGN_KEYCHAIN" ]] || BUILD_ENV+=(SC_CODESIGN_KEYCHAIN="$SIGN_KEYCHAIN")
/usr/bin/env "${BUILD_ENV[@]}" "$HERE/build-standard-app.sh" --dist
[[ -f "$UPLOAD" && ! -L "$UPLOAD" ]] || \
  fail mac_notarized_companion_upload_zip_missing

if ! /usr/bin/xcrun notarytool submit "$UPLOAD" \
    --keychain-profile "$NOTARY_PROFILE" --wait --output-format json >"$NOTARY_RESULT"; then
  [[ ! -f "$NOTARY_RESULT" ]] || /bin/cat "$NOTARY_RESULT" >&2
  fail mac_notarized_companion_notary_submission_failed
fi
NOTARY_FIELDS=("${(@f)$(/usr/bin/python3 - "$NOTARY_RESULT" <<'PY'
import json, re, sys
from pathlib import Path

try:
    result = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
except (OSError, UnicodeError, json.JSONDecodeError):
    raise SystemExit("mac_notarized_companion_notary_result_invalid")
if not isinstance(result, dict) or result.get("status") != "Accepted":
    raise SystemExit("mac_notarized_companion_notary_status_not_accepted")
submission = result.get("id")
if not isinstance(submission, str) or not re.fullmatch(r"[0-9A-Fa-f-]{36}", submission):
    raise SystemExit("mac_notarized_companion_notary_submission_id_invalid")
print(result["status"])
print(submission.lower())
PY
)}")
(( ${#NOTARY_FIELDS} == 2 )) || fail mac_notarized_companion_notary_result_invalid
NOTARY_ID="${NOTARY_FIELDS[2]}"

/usr/bin/xcrun stapler staple "$APP"
verify_notarized_app "$APP"

# The upload archive predates stapling. Remove it only inside the private staging directory, then
# create the public artifact from the stapled app and prove that extraction preserves its identity.
/bin/rm "$UPLOAD"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$APP" "$FINAL_STAGE"
[[ -f "$FINAL_STAGE" && ! -L "$FINAL_STAGE" ]] || \
  fail mac_notarized_companion_final_zip_missing
VERIFY_ROOT="$WORK/extracted"
/bin/mkdir "$VERIFY_ROOT"
/usr/bin/ditto -x -k "$FINAL_STAGE" "$VERIFY_ROOT"
TOP_LEVEL=("$VERIFY_ROOT"/*(DN))
(( ${#TOP_LEVEL} == 1 )) && \
  [[ "${TOP_LEVEL[1]:t}" == "$SC_MAC_STANDARD_APP_NAME.app" ]] || \
  fail mac_notarized_companion_zip_top_level_mismatch
EXTRACTED_APP="${TOP_LEVEL[1]}"
verify_notarized_app "$EXTRACTED_APP"
PYTHONPATH="$ROOT/tools" /usr/bin/python3 - "$APP" "$EXTRACTED_APP" <<'PY'
import sys
from pathlib import Path
from release_manifest import hash_artifact

left = hash_artifact(Path(sys.argv[1]))
right = hash_artifact(Path(sys.argv[2]))
if left != right or left[0] != "directory":
    raise SystemExit("mac_notarized_companion_extracted_tree_mismatch")
PY

FINAL_SHA256="$(/usr/bin/shasum -a 256 "$FINAL_STAGE" | /usr/bin/awk '{print $1}')"
/usr/bin/python3 "$PUBLISH_HELPER" publish "$FINAL_STAGE" "$FINAL_OUTPUT" >/dev/null
[[ "$(/usr/bin/shasum -a 256 "$FINAL_OUTPUT" | /usr/bin/awk '{print $1}')" == "$FINAL_SHA256" ]] || \
  fail mac_notarized_companion_published_hash_mismatch
print -- "mac_notarized_companion_published:$FINAL_OUTPUT"
print -- "sha256=$FINAL_SHA256"
print -- "notarySubmissionId=$NOTARY_ID"
