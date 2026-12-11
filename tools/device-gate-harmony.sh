#!/usr/bin/env bash
# Validate already-collected Harmony device evidence. This gate never installs or starts software.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VALIDATOR="$ROOT/tools/validate-device-evidence.py"
PYTHON="${PYTHON:-python3}"
EVIDENCE=""
RELEASE_MANIFEST=""
TARGET=""
HAS_TARGET=0
REQUIRE_PRESENTED=0
OPTICAL_EVIDENCE=""
OPTICAL_VIDEO=""
OPTICAL_OBSERVER_TOOL=""
OPTICAL_OBSERVER_OUTPUT=""
OPTICAL_TIME_SYNC_CALIBRATION=""
OPTICAL_REVIEWER_ATTESTATION=""
OPTICAL_REVIEWER_SIGNATURE=""

usage() {
  printf 'usage: %s --evidence FILE --release-manifest FILE [--target HDC_TARGET] [--require-presented --optical-evidence FILE --optical-video FILE --optical-observer-tool FILE --optical-observer-output FILE --optical-time-sync-calibration FILE --optical-reviewer-attestation FILE --optical-reviewer-signature FILE]\n' "$0" >&2
  exit 64
}

awaiting_device() {
  local reason="$1"
  shift
  printf 'awaiting-device reason=%s' "$reason" >&2
  if (( $# > 0 )); then
    printf ' %s' "$*" >&2
  fi
  printf '\n' >&2
  exit 75
}

while (( $# > 0 )); do
  case "$1" in
    --evidence)
      (( $# >= 2 )) || usage
      EVIDENCE="$2"
      shift 2
      ;;
    --release-manifest)
      (( $# >= 2 )) || usage
      RELEASE_MANIFEST="$2"
      shift 2
      ;;
    --target)
      (( $# >= 2 )) || usage
      TARGET="$2"
      HAS_TARGET=1
      shift 2
      ;;
    --require-presented)
      REQUIRE_PRESENTED=1
      shift
      ;;
    --optical-evidence|--optical-video|--optical-observer-tool|--optical-observer-output|--optical-time-sync-calibration|--optical-reviewer-attestation|--optical-reviewer-signature)
      (( $# >= 2 )) || usage
      case "$1" in
        --optical-evidence) OPTICAL_EVIDENCE="$2" ;;
        --optical-video) OPTICAL_VIDEO="$2" ;;
        --optical-observer-tool) OPTICAL_OBSERVER_TOOL="$2" ;;
        --optical-observer-output) OPTICAL_OBSERVER_OUTPUT="$2" ;;
        --optical-time-sync-calibration) OPTICAL_TIME_SYNC_CALIBRATION="$2" ;;
        --optical-reviewer-attestation) OPTICAL_REVIEWER_ATTESTATION="$2" ;;
        --optical-reviewer-signature) OPTICAL_REVIEWER_SIGNATURE="$2" ;;
      esac
      shift 2
      ;;
    *) usage ;;
  esac
done

[[ -n "$EVIDENCE" ]] || usage
[[ -n "$RELEASE_MANIFEST" ]] || usage

validator_args=("$EVIDENCE" --release-manifest "$RELEASE_MANIFEST" --expected-platform harmonyos)
(( REQUIRE_PRESENTED == 0 )) || validator_args+=(--require-presented)
optical_values=("$OPTICAL_EVIDENCE" "$OPTICAL_VIDEO" "$OPTICAL_OBSERVER_TOOL" "$OPTICAL_OBSERVER_OUTPUT" "$OPTICAL_TIME_SYNC_CALIBRATION" "$OPTICAL_REVIEWER_ATTESTATION" "$OPTICAL_REVIEWER_SIGNATURE")
optical_count=0
for value in "${optical_values[@]}"; do
  [[ -z "$value" ]] || optical_count=$((optical_count + 1))
done
(( optical_count == 0 || optical_count == 7 )) || usage
if (( optical_count == 7 )); then
  validator_args+=(--optical-evidence "$OPTICAL_EVIDENCE" --optical-video "$OPTICAL_VIDEO")
  validator_args+=(--optical-observer-tool "$OPTICAL_OBSERVER_TOOL" --optical-observer-output "$OPTICAL_OBSERVER_OUTPUT")
  validator_args+=(--optical-time-sync-calibration "$OPTICAL_TIME_SYNC_CALIBRATION")
  validator_args+=(--optical-reviewer-attestation "$OPTICAL_REVIEWER_ATTESTATION" --optical-reviewer-signature "$OPTICAL_REVIEWER_SIGNATURE")
fi

if (( HAS_TARGET == 0 )); then
  exec "$PYTHON" "$VALIDATOR" "${validator_args[@]}"
fi

[[ -n "$TARGET" ]] || awaiting_device target-empty
[[ -f "$EVIDENCE" ]] || awaiting_device evidence-missing

# Release/evidence integrity is checked before device discovery. An absent device may yield only
# awaiting-device; it must never hide a malformed manifest, a changed artifact, or fabricated facts.
"$PYTHON" "$VALIDATOR" "${validator_args[@]}" >/dev/null

if [[ -n "${HDC:-}" ]]; then
  [[ -x "$HDC" ]] || awaiting_device hdc-unavailable
  hdc_bin="$HDC"
elif command -v hdc >/dev/null 2>&1; then
  hdc_bin="$(command -v hdc)"
else
  awaiting_device hdc-unavailable
fi

if ! target_output="$("$hdc_bin" list targets 2>&1)"; then
  awaiting_device hdc-list-failed
fi

target_count=0
only_target=""
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [[ -z "$line" || "$line" == "[Empty]" ]] && continue
  [[ "$line" != *[[:space:]]* ]] || awaiting_device hdc-list-failed
  target_count=$((target_count + 1))
  only_target="$line"
done <<< "$target_output"

if (( target_count == 0 )); then
  awaiting_device hdc-empty
fi
if (( target_count > 1 )); then
  awaiting_device hdc-multiple "count=$target_count"
fi
if [[ "$only_target" != "$TARGET" ]]; then
  awaiting_device target-not-attached
fi

target_hash="$(printf '%s' "$TARGET" | shasum -a 256)"
target_hash="${target_hash%% *}"
exec "$PYTHON" "$VALIDATOR" "${validator_args[@]}" --expected-device-sha256 "$target_hash"
