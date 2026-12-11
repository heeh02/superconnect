#!/usr/bin/env bash
# Collect and validate v2 from one already-running Android Standard session. It never accepts a supplied
# evidence JSON and never installs, starts, stops, or removes software on the device.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PYTHON="${PYTHON:-python3}"
args=("$@")
if [[ -n "${ADB:-}" ]]; then args+=(--adb "$ADB"); fi
exec "$PYTHON" "$ROOT/tools/collect-android-device-evidence-v2.py" "${args[@]}"
