#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$ROOT/tools/device-gate-android.sh"
VALIDATOR="$ROOT/tools/validate-android-device-evidence-v2.py"
FAKE_ADB="$ROOT/tools/tests/fixtures/android-device-evidence-v2/fake_adb.py"
TRANSCRIPT="$ROOT/tools/tests/fixtures/android-device-evidence-v2/pass.json"
PYTHON="${PYTHON:-python3}"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-android-device-v2.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
MANIFEST="$TEMP/release-manifest-v2.json"
OUTPUT="$TEMP/evidence-v2.json"
ADB_LOG="$TEMP/adb.log"
ADB_STATE="$TEMP/adb.state"
APKSIGNER="$TEMP/apksigner"
SIGNER='3333333333333333333333333333333333333333333333333333333333333333'

"$PYTHON" - "$ROOT" "$TEMP" <<'PY'
import sys
from pathlib import Path
sys.path.insert(0, str(Path(sys.argv[1]) / "tools" / "tests"))
from test_android_device_evidence_v2 import create_release
create_release(Path(sys.argv[2]))
PY

cat > "$APKSIGNER" <<EOF
#!/usr/bin/env bash
printf '%s\n' 'Signer #1 certificate SHA-256 digest: $SIGNER'
EOF
chmod +x "$APKSIGNER" "$FAKE_ADB"
: > "$ADB_LOG"
: > "$ADB_STATE"

fail() { printf 'FAIL: %s\n' "$1" >&2; exit 1; }
capture() { set +e; LAST_OUTPUT="$("$@" 2>&1)"; LAST_STATUS=$?; set -e; }
expect_status() {
  local expected="$1" needle="$2"; shift 2
  capture "$@"
  [[ "$LAST_STATUS" -eq "$expected" ]] || fail "expected $expected got $LAST_STATUS: $LAST_OUTPUT"
  [[ "$LAST_OUTPUT" == *"$needle"* ]] || fail "missing '$needle': $LAST_OUTPUT"
}
run_gate() {
  env ADB="$FAKE_ADB" SC_FAKE_ADB_LOG="$ADB_LOG" SC_FAKE_ADB_STATE="$ADB_STATE" \
    SC_FAKE_APK="$TEMP/artifacts/android-standard.apk" SC_FAKE_TRANSCRIPT="$TRANSCRIPT" \
    SC_ANDROID_EVIDENCE_SAMPLE_INTERVAL_SECONDS=0 \
    "$GATE" --manifest "$MANIFEST" --output "$OUTPUT" --apksigner "$APKSIGNER" "$@"
}
run_gate_mode() { SC_FAKE_ADB_MODE="$1" run_gate; }

expect_status 2 'unrecognized arguments: --evidence' run_gate --evidence "$TRANSCRIPT"
[[ ! -s "$ADB_LOG" ]] || fail 'v1 evidence argument reached adb'
expect_status 1 'reason=expected-device-sha256' run_gate --expected-device-sha256 invalid
[[ ! -s "$ADB_LOG" ]] || fail 'invalid expected-device hash reached adb'

expect_status 75 'awaiting-device reason=adb-unavailable' \
  env ADB="$TEMP/missing-adb" "$GATE" --manifest "$MANIFEST" --output "$OUTPUT" --apksigner "$APKSIGNER"
expect_status 75 'awaiting-device reason=adb-empty' run_gate_mode empty
expect_status 75 'awaiting-device reason=adb-list' run_gate_mode devices-timeout
expect_status 75 'awaiting-device reason=adb-not-ready' run_gate_mode unauthorized
expect_status 75 'awaiting-device reason=adb-multiple detail=count=2' run_gate_mode multiple
for mode in emulator-serial emulator-qemu emulator-hardware; do
  rm -f "$OUTPUT"
  expect_status 75 'awaiting-device reason=emulator-not-physical' run_gate_mode "$mode"
  [[ ! -e "$OUTPUT" ]] || fail "$mode published physical device evidence"
done
rm -f "$OUTPUT"
expect_status 75 'awaiting-device reason=device-classification' \
  run_gate_mode unknown-device-class
[[ ! -e "$OUTPUT" ]] || fail 'unknown device class published physical device evidence'
expect_status 75 'awaiting-device reason=package-not-installed' run_gate_mode not-installed
expect_status 75 'awaiting-device reason=package-not-running' run_gate_mode not-running
expect_status 1 'reason=package-path' run_gate_mode split

rm -f "$OUTPUT"
expect_status 1 'reason=installed-changed' run_gate_mode replace-after-pull
[[ ! -e "$OUTPUT" ]] || fail 'mid-run installed APK replacement published evidence'

printf 'sentinel\n' > "$OUTPUT"
expect_status 1 'reason=command-timeout' run_gate_mode late-timeout
[[ "$(cat "$OUTPUT")" == sentinel ]] || fail 'timed-out collection replaced existing output'
expect_status 1 'reason=app-transcript' run_gate_mode bad-transcript
[[ "$(cat "$OUTPUT")" == sentinel ]] || fail 'failed collection replaced existing output'

: > "$ADB_LOG"
rm -f "$OUTPUT"
expect_status 0 'android-device-evidence-v2-collected' run_gate
[[ -s "$OUTPUT" ]] || fail 'collector did not atomically publish evidence'
"$PYTHON" "$VALIDATOR" "$OUTPUT" --release-manifest "$MANIFEST" >/dev/null
[[ "$LAST_OUTPUT" != *'fixture-android-v2'* ]] || fail 'raw device serial leaked'
grep -Fq '"deviceClass": "physical-unattested"' "$OUTPUT" || \
  fail 'collector did not bind normalized physical non-attested device class'

while IFS= read -r invocation; do
  [[ "$invocation" != *' install '* && "$invocation" != *' uninstall '* && \
     "$invocation" != *' am start '* && "$invocation" != *' force-stop '* && \
     "$invocation" != *' rm '* ]] || fail "mutating adb call: $invocation"
  [[ "$invocation" != *' run-as '* && "$invocation" != *' logcat '* ]] || \
    fail "forbidden evidence seam: $invocation"
done < "$ADB_LOG"

grep -Fq -- '-s fixture-android-v2 shell dumpsys activity service com.superconnect.receiver/com.superconnect.receiver.StandardMediaProjectionService' \
  "$ADB_LOG" || fail 'collector did not address the manifest service by full ComponentName'
if grep -Fq -- 'com.superconnect.receiver/.StandardMediaProjectionService' "$ADB_LOG"; then
  fail 'collector used applicationId-relative service shorthand'
fi
pid_fences="$(grep -Fc -- 'shell pidof -s com.superconnect.receiver' "$ADB_LOG")"
(( pid_fences == 3 )) || fail 'collector did not fence PID/start before, after transcript, and after installed snapshot'
apk_pulls="$(grep -Fc -- 'exec-out cat /data/app/fixture/base.apk' "$ADB_LOG")"
(( apk_pulls == 2 )) || fail 'collector did not snapshot installed APK before and after transcript'

printf 'PASS: Android device evidence v2 collector (read-only, manifest/APK/process/app bound)\n'
