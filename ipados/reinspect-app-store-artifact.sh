#!/bin/zsh
# Reinspect a real App Store Connect IPA emitted by build-app-store.sh.
# This is a platform-local invocation contract, not signed-stage evidence.
set -euo pipefail

usage() {
  print -u2 -- 'usage: reinspect-app-store-artifact.sh --base-draft PATH --standard-ipa PATH --output PATH --export-options PATH --core-archive PATH --core-receipt PATH --core-abi-manifest PATH --commercial-archive PATH --expected-team-id TEAM --expected-version VERSION --expected-build BUILD --expected-certificate-sha256 SHA256'
}

fail() {
  print -u2 -- "$1"
  exit 1
}

absolute_path() {
  if [[ "$1" == /* ]]; then
    print -r -- "$1"
  else
    print -r -- "$PWD/$1"
  fi
}

require_regular() {
  [[ -f "$1" && ! -L "$1" ]] || fail "$2"
}

root=${0:A:h:h}
builder="$root/ipados/build-app-store.sh"
identity_checker="$root/tools/ipados_release_identity.py"
binder="$root/tools/ipados_release_manifest_v3.py"
core_checker="$root/tools/build-core-ffi.sh"
core_receipt_verifier="$root/tools/core_ffi_receipt.py"
host_fixture="$root/tools/check-ipados-xcode-integration.sh"

for dependency in "$builder" "$identity_checker" "$binder" "$core_checker" "$core_receipt_verifier"; do
  [[ -f "$dependency" && ! -L "$dependency" ]] || fail 'ipados_reinspection_official_tool_missing'
done

typeset -A seen
base_draft=''
standard_ipa=''
output=''
export_options=''
core_archive=''
core_receipt=''
core_abi_manifest=''
commercial_archive=''
expected_team=''
expected_version=''
expected_build=''
expected_certificate=''

while (( $# > 0 )); do
  option="$1"
  case "$option" in
    --base-draft|--standard-ipa|--output|--export-options|--core-archive|--core-receipt|--core-abi-manifest|--commercial-archive|--expected-team-id|--expected-version|--expected-build|--expected-certificate-sha256)
      (( $# >= 2 )) || { usage; fail 'ipados_reinspection_argument_missing_value'; }
      [[ "$2" != --* && -z "${seen[$option]-}" ]] || {
        usage; fail 'ipados_reinspection_arguments_must_be_exact_and_unique'
      }
      seen[$option]=1
      case "$option" in
        --base-draft) base_draft="$2" ;;
        --standard-ipa) standard_ipa="$2" ;;
        --output) output="$2" ;;
        --export-options) export_options="$2" ;;
        --core-archive) core_archive="$2" ;;
        --core-receipt) core_receipt="$2" ;;
        --core-abi-manifest) core_abi_manifest="$2" ;;
        --commercial-archive) commercial_archive="$2" ;;
        --expected-team-id) expected_team="$2" ;;
        --expected-version) expected_version="$2" ;;
        --expected-build) expected_build="$2" ;;
        --expected-certificate-sha256) expected_certificate="$2" ;;
      esac
      shift 2
      ;;
    *)
      usage
      fail 'ipados_reinspection_unknown_argument'
      ;;
  esac
done

for option in --base-draft --standard-ipa --output --export-options --core-archive --core-receipt --core-abi-manifest --commercial-archive --expected-team-id --expected-version --expected-build --expected-certificate-sha256; do
  [[ -n "${seen[$option]-}" ]] || { usage; fail 'ipados_reinspection_required_argument_missing'; }
done

base_draft="$(absolute_path "$base_draft")"
standard_ipa="$(absolute_path "$standard_ipa")"
output="$(absolute_path "$output")"
export_options="$(absolute_path "$export_options")"
core_archive="$(absolute_path "$core_archive")"
core_receipt="$(absolute_path "$core_receipt")"
core_abi_manifest="$(absolute_path "$core_abi_manifest")"
commercial_archive="$(absolute_path "$commercial_archive")"

# The disabled-signing host fixture is source/integration evidence only, never an export candidate.
[[ "$standard_ipa" != "$host_fixture" ]] || fail 'ipados_reinspection_unsigned_host_fixture_rejected'
[[ "$standard_ipa" == *.ipa && -f "$standard_ipa" && ! -L "$standard_ipa" ]] || \
  fail 'ipados_reinspection_exported_ipa_required'

require_regular "$base_draft" 'ipados_reinspection_base_draft_missing_or_unsafe'
require_regular "$export_options" 'ipados_reinspection_export_options_missing_or_unsafe'
require_regular "$core_archive" 'ipados_reinspection_core_archive_missing_or_unsafe'
require_regular "$core_receipt" 'ipados_reinspection_core_receipt_missing_or_unsafe'
require_regular "$core_abi_manifest" 'ipados_reinspection_core_abi_manifest_missing_or_unsafe'
require_regular "$commercial_archive" 'ipados_reinspection_commercial_archive_missing_or_unsafe'

[[ -d "${output:h}" && ! -L "${output:h}" && ! -e "$output" && ! -L "$output" ]] || \
  fail 'ipados_reinspection_output_must_be_new_file'
[[ "${output:h:A}" == "${base_draft:h:A}" && "${output:e}" == json ]] || \
  fail 'ipados_reinspection_output_must_be_new_json_beside_base'
case "$base_draft" in
  "$root"/*) fail 'ipados_reinspection_release_inputs_must_be_external' ;;
esac

[[ ${#expected_team} == 10 && "$expected_team" != *[^A-Z0-9]* ]] || \
  fail 'ipados_reinspection_expected_team_invalid'
[[ ${#expected_certificate} == 64 && "$expected_certificate" != *[^0-9a-f]* ]] || \
  fail 'ipados_reinspection_expected_certificate_invalid'
[[ -n "$expected_version" && "$expected_version" != *[[:space:]]* ]] || \
  fail 'ipados_reinspection_expected_version_invalid'
[[ -n "$expected_build" && "$expected_build" != *[[:space:]]* ]] || \
  fail 'ipados_reinspection_expected_build_invalid'

[[ "$(/usr/bin/plutil -extract method raw "$export_options" 2>/dev/null || true)" == app-store-connect ]] || \
  fail 'ipados_reinspection_export_method_must_be_app_store_connect'
[[ "$(/usr/bin/plutil -extract teamID raw "$export_options" 2>/dev/null || true)" == "$expected_team" ]] || \
  fail 'ipados_reinspection_export_team_mismatch'
for tool in /usr/bin/codesign /usr/bin/security /usr/bin/lipo /usr/bin/nm /usr/bin/ditto /usr/bin/plutil; do
  [[ -x "$tool" ]] || fail 'ipados_reinspection_apple_tool_missing'
done

"$core_checker" --verify-archive "$core_archive" \
  --target aarch64-apple-ios --profile ffi-release --variant full
env -u DEVELOPER_DIR python3 "$core_receipt_verifier" verify \
  --receipt "$core_receipt" --archive "$core_archive" \
  --abi-manifest "$core_abi_manifest" --target aarch64-apple-ios \
  --profile ffi-release --variant full --require-clean

rust_sysroot="$("$root/tools/with-rust-toolchain.sh" rustc --print sysroot)"
rust_host="$("$root/tools/with-rust-toolchain.sh" rustc -vV | sed -n 's/^host: //p')"
llvm_nm="$rust_sysroot/lib/rustlib/$rust_host/bin/llvm-nm"
[[ -x "$llvm_nm" ]] || fail 'ipados_reinspection_commercial_symbol_tool_missing'
if ! "$llvm_nm" -gj --defined-only "$commercial_archive" 2>/dev/null | \
    /usr/bin/grep -qx '_sc_commercial_grant_verify_v1'; then
  fail 'ipados_reinspection_commercial_symbol_missing'
fi

[[ -z "$(/usr/bin/git -C "$root" status --porcelain=v1 --untracked-files=all)" ]] || \
  fail 'ipados_reinspection_source_must_be_clean'

# The v3 binder invokes ipados_release_identity.py for the source IPA and its copied artifact.
# That inspector accepts only Apple Distribution authority and rejects ad-hoc/Apple Development
# signatures, non-App-Store profiles, bad entitlements, wrong team, and missing Core symbols.
python3 "$binder" \
  --base-draft "$base_draft" \
  --standard-ipa "$standard_ipa" \
  --output "$output" \
  --expected-team-id "$expected_team" \
  --expected-version "$expected_version" \
  --expected-build "$expected_build" \
  --expected-certificate-sha256 "$expected_certificate"
print -- "ipados_reinspection_valid_manifest=$output"
