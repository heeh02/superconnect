#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h:h}"
FORMAL="$ROOT/mac/build-notarized-companion.sh"
BUILDER="$ROOT/mac/build-app.sh"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-notary-fixture.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

fail() { print -u2 -- "mac_notarized_companion_fixture:$1"; exit 1; }
expect_failure() {
  local diagnostic="$1"; shift
  if "$@" >"$TMP/failure.log" 2>&1; then
    fail "expected_failure:$diagnostic"
  fi
  grep -Fq -- "$diagnostic" "$TMP/failure.log" || {
    sed -n '1,100p' "$TMP/failure.log" >&2
    fail "missing_diagnostic:$diagnostic"
  }
}

[[ -x "$FORMAL" ]] || fail formal_builder_missing
zsh -n "$FORMAL" "$BUILDER"
expect_failure mac_notarized_companion_developer_id_required env -i PATH=/usr/bin:/bin \
  HOME="$HOME" "$FORMAL"
expect_failure mac_notarized_companion_notary_profile_required env -i PATH=/usr/bin:/bin \
  HOME="$HOME" SC_MAC_DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture (TEAM123456)' \
  "$FORMAL"
expect_failure mac_notarized_companion_expected_signer_sha256_required env -i \
  PATH=/usr/bin:/bin HOME="$HOME" \
  SC_MAC_DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture (TEAM123456)' \
  SC_MAC_NOTARY_KEYCHAIN_PROFILE=fixture "$FORMAL"
touch "$TMP/existing.zip"
expect_failure mac_notarized_companion_output_must_be_new_zip env -i PATH=/usr/bin:/bin \
  HOME="$HOME" SC_MAC_DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture (TEAM123456)' \
  SC_MAC_NOTARY_KEYCHAIN_PROFILE=fixture \
  SC_MAC_EXPECTED_SIGNER_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  SC_MAC_NOTARIZED_OUTPUT="$TMP/existing.zip" "$FORMAL"
expect_failure 'mac_notarized_companion_tool_override_forbidden:SC_CODESIGN_BIN' env -i \
  PATH=/usr/bin:/bin HOME="$HOME" \
  SC_MAC_DEVELOPER_ID_APPLICATION='Developer ID Application: Fixture (TEAM123456)' \
  SC_MAC_NOTARY_KEYCHAIN_PROFILE=fixture \
  SC_MAC_EXPECTED_SIGNER_SHA256=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa \
  SC_MAC_NOTARIZED_OUTPUT="$TMP/new.zip" SC_CODESIGN_BIN="$TMP/fake" "$FORMAL"
expect_failure mac_formal_developer_id_required env -i PATH=/usr/bin:/bin HOME="$HOME" \
  SC_APP_PATH="$TMP/Superconnect.app" "$BUILDER" --dist
expect_failure mac_formal_expected_signer_sha256_required env -i PATH=/usr/bin:/bin \
  HOME="$HOME" SC_APP_PATH="$TMP/Superconnect.app" \
  SC_CODESIGN_IDENTITY='Developer ID Application: Fixture (TEAM123456)' "$BUILDER" --dist

/usr/bin/python3 - "$FORMAL" "$BUILDER" <<'PY'
from pathlib import Path
import sys


def reject(errors: list[str], condition: bool, label: str) -> None:
    if not condition:
        errors.append(label)


def validate(formal: str, builder: str) -> list[str]:
    errors: list[str] = []
    required = [
        "mac_notarized_companion_source_must_be_clean",
        "mac_notarized_companion_output_must_be_new_zip",
        "notarytool submit",
        'result.get("status") != "Accepted"',
        "/usr/bin/xcrun stapler staple",
        'verify_notarized_app "$APP"',
        '/bin/rm "$UPLOAD"',
        "--sequesterRsrc --keepParent",
        '/usr/bin/ditto -x -k "$FINAL_STAGE"',
        'verify_notarized_app "$EXTRACTED_APP"',
        "from release_manifest import hash_artifact",
        'publish "$FINAL_STAGE" "$FINAL_OUTPUT"',
        "mac_notarized_companion_published_hash_mismatch",
    ]
    for token in required:
        reject(errors, token in formal, "formal_missing:" + token)
    ordered = [
        '"$HERE/build-standard-app.sh" --dist',
        "notarytool submit",
        'result.get("status") != "Accepted"',
        "/usr/bin/xcrun stapler staple",
        'verify_notarized_app "$APP"',
        '/bin/rm "$UPLOAD"',
        "/usr/bin/ditto -c -k --sequesterRsrc --keepParent",
        '/usr/bin/ditto -x -k "$FINAL_STAGE"',
        'verify_notarized_app "$EXTRACTED_APP"',
        'publish "$FINAL_STAGE" "$FINAL_OUTPUT"',
    ]
    positions = [formal.find(token) for token in ordered]
    reject(errors, all(position >= 0 for position in positions), "formal_order_marker")
    reject(errors, positions == sorted(positions), "formal_order")
    reject(errors, formal.count("notarytool submit") == 1, "notary_submit_count")
    reject(errors, formal.count("stapler staple") == 1, "stapler_staple_count")
    reject(errors, formal.count('verify_notarized_app "$EXTRACTED_APP"') == 1,
           "extracted_verify_count")
    builder_required = [
        "mac_formal_developer_id_required",
        "mac_formal_expected_signer_sha256_required",
        "mac_formal_source_must_be_clean",
        "mac_formal_app_output_must_be_new",
        "mac_formal_developer_id_identity_unavailable",
        "mac_formal_signer_sha256_mismatch",
        "--options runtime --timestamp",
        "This pre-staple archive is not a public release artifact.",
    ]
    for token in builder_required:
        reject(errors, token in builder, "builder_missing:" + token)
    return errors


formal_path, builder_path = map(Path, sys.argv[1:])
formal = formal_path.read_text(encoding="utf-8")
builder = builder_path.read_text(encoding="utf-8")
errors = validate(formal, builder)
if errors:
    raise SystemExit("mac_notarized_companion_source_contract:" + ",".join(errors))

mutants = {
    "acceptance": formal.replace('result.get("status") != "Accepted"',
                                  'result.get("status") != "Invalid"', 1),
    "staple_order": formal.replace('/usr/bin/xcrun stapler staple "$APP"\n', "", 1)
                            .replace('/bin/rm "$UPLOAD"',
                                     '/bin/rm "$UPLOAD"\n/usr/bin/xcrun stapler staple "$APP"', 1),
    "extracted_verify": formal.replace('verify_notarized_app "$EXTRACTED_APP"',
                                         'print -r -- "$EXTRACTED_APP"', 1),
    "no_replace_publish": formal.replace(
        '/usr/bin/python3 "$PUBLISH_HELPER" publish "$FINAL_STAGE" "$FINAL_OUTPUT"',
        'cp "$FINAL_STAGE" "$FINAL_OUTPUT"', 1),
}
for name, mutant in mutants.items():
    if not validate(mutant, builder):
        raise SystemExit("mac_notarized_companion_mutant_accepted:" + name)
print("mac_notarized_companion_fixture_ok")
PY
