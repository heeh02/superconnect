#!/bin/zsh
set -euo pipefail

root=${0:A:h:h:h}
source_script="$root/ipados/build-app-store.sh"
tmp=$(mktemp -d "${TMPDIR:-/tmp}/sc-ipados-store-fixture.XXXXXX")
trap 'rm -rf "$tmp" "$tmp-output"' EXIT
fixture="$tmp/repo"
mkdir -p "$fixture/ipados" "$fixture/tools" "$fixture/release" \
  "$fixture/fake-developer/usr/bin" "$tmp-output"
cp "$source_script" "$fixture/ipados/build-app-store.sh"
cp "$root/release/TOOLCHAINS.lock.json" "$fixture/release/TOOLCHAINS.lock.json"
printf '#!/bin/zsh\nexit 0\n' > "$fixture/tools/build-core-ffi.sh"
printf '#!/usr/bin/env python3\nraise SystemExit(0)\n' > "$fixture/tools/core_ffi_receipt.py"
printf '#!/usr/bin/env python3\n' > "$fixture/tools/harmony_release_publish.py"
printf '#!/usr/bin/env python3\n' > "$fixture/tools/ipados_release_identity.py"
printf '#!/bin/zsh\nprint -u2 fake_xcode_invoked\nexit 73\n' > "$fixture/fake-developer/usr/bin/xcodebuild"
chmod +x "$fixture/ipados/build-app-store.sh" "$fixture/tools/build-core-ffi.sh" \
  "$fixture/tools/core_ffi_receipt.py" "$fixture/fake-developer/usr/bin/xcodebuild"
printf 'fixture archive\n' > "$fixture/core.a"
printf '{}\n' > "$fixture/core-receipt.json"
printf '{}\n' > "$fixture/core-abi-manifest-v1.json"
cat > "$fixture/export.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>method</key><string>app-store-connect</string>
<key>teamID</key><string>TEAM123456</string>
</dict></plist>
PLIST
git -C "$fixture" init -q
git -C "$fixture" -c user.name=fixture -c user.email=fixture@example.invalid \
  add ipados tools release fake-developer core.a core-receipt.json \
    core-abi-manifest-v1.json export.plist
git -C "$fixture" -c user.name=fixture -c user.email=fixture@example.invalid \
  commit -qm fixture

run_fixture() {
  local expected=$1 output=$2 team=${3:-TEAM123456} cert=${4:-$(printf a%.0s {1..64})}
  local export_plist=${5:-$fixture/export.plist} expected_rc=${6:-1}
  local log="$tmp/$expected.log" rc=0
  SC_IPADOS_CORE_ARCHIVE="$fixture/core.a" \
  SC_IPADOS_CORE_RECEIPT="$fixture/core-receipt.json" \
  SC_IPADOS_CORE_ABI_MANIFEST="$fixture/core-abi-manifest-v1.json" \
  SC_IPADOS_DEVELOPMENT_TEAM="$team" SC_IPADOS_EXPECTED_TEAM_ID=TEAM123456 \
  SC_IPADOS_EXPECTED_CERT_SHA256="$cert" SC_IPADOS_OUTPUT_IPA="$output" \
  DEVELOPER_DIR="$fixture/fake-developer" \
    zsh "$fixture/ipados/build-app-store.sh" "$export_plist" >"$log" 2>&1 || rc=$?
  [[ "$rc" == "$expected_rc" ]] || { cat "$log" >&2; print -u2 "ipados_store_fixture_rc:$expected:$rc"; exit 1; }
  grep -Fq "$expected" "$log" || { cat "$log" >&2; print -u2 "ipados_store_fixture_missing:$expected"; exit 1; }
}

run_fixture ipados_release_team_identity_mismatch "$tmp-output/team.ipa" OTHER12345
run_fixture ipados_release_invalid_expected_certificate_sha256 "$tmp-output/cert.ipa" TEAM123456 bad
touch "$tmp-output/existing.ipa"
run_fixture ipados_release_output_must_be_new_ipa "$tmp-output/existing.ipa"
sed 's/TEAM123456/OTHER12345/' "$fixture/export.plist" > "$tmp/wrong-team.plist"
sed 's/app-store-connect/development/' "$fixture/export.plist" > "$tmp/wrong-method.plist"
run_fixture ipados_release_export_method_must_be_app_store_connect "$tmp-output/method.ipa" TEAM123456 \
  "$(printf a%.0s {1..64})" "$tmp/wrong-method.plist"
run_fixture ipados_release_export_team_mismatch "$tmp-output/export.ipa" TEAM123456 \
  "$(printf a%.0s {1..64})" "$tmp/wrong-team.plist"
run_fixture fake_xcode_invoked "$tmp-output/final.ipa" TEAM123456 \
  "$(printf a%.0s {1..64})" "$fixture/export.plist" 73

print 'ipados_app_store_fixture_ok'
