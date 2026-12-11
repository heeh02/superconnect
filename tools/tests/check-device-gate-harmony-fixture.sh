#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
GATE="$ROOT/tools/device-gate-harmony.sh"
EVIDENCE="$ROOT/tools/tests/fixtures/device-evidence/pass-periodic.json"
MANIFEST="$ROOT/tools/tests/fixtures/release-manifest/release-manifest-v1.json"
TEMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-device-gate.XXXXXX")"
trap 'rm -rf "$TEMP"' EXIT
FAKE_HDC="$TEMP/hdc"
HDC_LOG="$TEMP/hdc.log"

cat > "$FAKE_HDC" <<'FAKE'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$HDC_LOG"
printf '%s' "${HDC_OUTPUT:-}"
exit "${HDC_EXIT:-0}"
FAKE
chmod +x "$FAKE_HDC"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

capture() {
  set +e
  LAST_OUTPUT="$("$@" 2>&1)"
  LAST_STATUS=$?
  set -e
}

expect_status() {
  local expected="$1"
  local needle="$2"
  shift 2
  capture "$@"
  [[ "$LAST_STATUS" -eq "$expected" ]] || fail "expected status $expected, got $LAST_STATUS: $LAST_OUTPUT"
  [[ "$LAST_OUTPUT" == *"$needle"* ]] || fail "missing diagnostic '$needle': $LAST_OUTPUT"
}

: > "$HDC_LOG"
expect_status 0 'device-evidence-valid contract=v1' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST"
[[ ! -s "$HDC_LOG" ]] || fail '--evidence alone must not query hdc'

expect_status 75 'awaiting-device reason=evidence-missing' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='fixture-target-01' \
  "$GATE" --evidence "$TEMP/missing.json" --release-manifest "$MANIFEST" \
  --target fixture-target-01
[[ ! -s "$HDC_LOG" ]] || fail 'missing evidence must be checked before hdc'

expect_status 1 'device-evidence-invalid code=release-manifest-missing' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='fixture-target-01' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$TEMP/missing-manifest.json" \
  --target fixture-target-01
[[ ! -s "$HDC_LOG" ]] || fail 'missing release manifest must be checked before hdc'

expect_status 75 'awaiting-device reason=hdc-empty' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01
expect_status 75 'awaiting-device reason=hdc-empty' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='[Empty]' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01
expect_status 75 'awaiting-device reason=hdc-multiple count=2' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT=$'fixture-target-01\nsecond-target\n' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01
expect_status 75 'awaiting-device reason=target-not-attached' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='another-target' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01
expect_status 75 'awaiting-device reason=hdc-list-failed' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='' HDC_EXIT=1 \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01
expect_status 75 'awaiting-device reason=hdc-list-failed' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='Connect server failed' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01

expect_status 1 'device-evidence-invalid code=device-target' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='another-target' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target another-target
[[ "$LAST_OUTPUT" != *'another-target'* ]] || fail 'raw target leaked into validator output'

expect_status 0 'device-evidence-valid contract=v1' \
  env HDC="$FAKE_HDC" HDC_LOG="$HDC_LOG" HDC_OUTPUT='fixture-target-01' \
  "$GATE" --evidence "$EVIDENCE" --release-manifest "$MANIFEST" --target fixture-target-01

while IFS= read -r invocation; do
  [[ "$invocation" == 'list targets' ]] || fail "mutating or unexpected hdc invocation: $invocation"
done < "$HDC_LOG"

printf '{"contract":' > "$TEMP/malformed.json"
expect_status 1 'device-evidence-invalid code=evidence-unreadable' \
  "$GATE" --evidence "$TEMP/malformed.json" --release-manifest "$MANIFEST"

printf 'PASS: Harmony device gate fixture (validation only, no device mutation)\n'
