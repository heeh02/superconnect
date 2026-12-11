#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
full=0
list_only=0

usage() {
  printf 'usage: %s [--full] [--list]\n' "$0" >&2
  exit 64
}

while (( $# > 0 )); do
  case "$1" in
    --full) full=1 ;;
    --list) list_only=1 ;;
    *) usage ;;
  esac
  shift
done

host_gates=(
  core-layout
  core-abi
  secure-connection-runtime
  cross-platform-capabilities
  commercial-offerings
  release-manifest-v3-contract
  commercial-license
  commercial-license-service
  ui-theme
  module-size
  mac-core-active
  mac-optical-watermark
  mac-connection-recovery-active
  mac-receiver-progress-portable
  mac-private-receiver-transport
  mac-private-receiver-wire-ingress
  mac-private-session-control-wire
  mac-private-receiver-media-control
  mac-private-responder-owner-transport
  windows-portable
  harmony-active-host
  android-capability-active
  android-intent-v2-active
  android-listener-active
  android-input-ownership-active
  android-receiver-presentation-active
  android-standard-source-session-active
  android-recovery-native-boundary
  android-ui-status
)
full_gates=(harmony-hap ipados-adapter)

if (( list_only == 1 )); then
  printf '%s\n' "${host_gates[@]}"
  if (( full == 1 )); then
    printf '%s\n' "${full_gates[@]}"
  fi
  exit 0
fi

run_gate() {
  local gate_id="$1"
  shift
  printf '\n== %s ==\n' "$gate_id"
  "$@"
}

run_windows_portable() {
  cmake -S "$ROOT/windows" -B "$ROOT/.build/platform-windows-portable" \
    -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=OFF
  cmake --build "$ROOT/.build/platform-windows-portable" --parallel
  ctest --test-dir "$ROOT/.build/platform-windows-portable" --output-on-failure
}

run_harmony_haps() {
  SC_DEVECO_HOME="${SC_DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}" \
    bash "$ROOT/tools/gates/run-harmony-hap.sh"
}

run_gate core-layout zsh "$ROOT/tools/check-core-layout.sh"
run_gate core-abi zsh "$ROOT/tools/check-core-abi.sh"
run_gate secure-connection-runtime zsh "$ROOT/tools/check-secure-connection-runtime.sh"
run_gate cross-platform-capabilities python3 "$ROOT/tools/check_cross_platform_capabilities.py"
run_gate commercial-offerings python3 "$ROOT/tools/check-commercial-offerings.py"
run_gate release-manifest-v3-contract zsh "$ROOT/tools/check-release-manifest-v3.sh"
run_gate commercial-license zsh "$ROOT/tools/check-commercial-license.sh"
run_gate commercial-license-service zsh "$ROOT/tools/check-commercial-license-service.sh"
run_gate ui-theme zsh "$ROOT/tools/check-ui-theme.sh"
run_gate module-size zsh "$ROOT/tools/check-module-size.sh"
run_gate mac-core-active bash "$ROOT/mac/test-core-active.sh" --disable-sandbox
run_gate mac-optical-watermark bash "$ROOT/tools/check-mac-optical-watermark.sh"
run_gate mac-connection-recovery-active zsh "$ROOT/tools/check-mac-connection-recovery-active.sh"
run_gate mac-receiver-progress-portable bash "$ROOT/tools/check-mac-portable-receiver-progress.sh"
run_gate mac-private-receiver-transport bash "$ROOT/tools/check-mac-private-receiver-transport.sh"
run_gate mac-private-receiver-wire-ingress bash "$ROOT/tools/check-mac-private-receiver-wire-ingress.sh"
run_gate mac-private-session-control-wire bash "$ROOT/mac/test-core-active.sh" --disable-sandbox \
  --filter MacPrivateSessionControlWireTests
run_gate mac-private-receiver-media-control bash "$ROOT/tools/check-mac-private-receiver-media-control.sh"
run_gate mac-private-responder-owner-transport bash "$ROOT/mac/test-core-active.sh" --disable-sandbox \
  --filter MacPrivateResponderOwnerTransportAdapterTests
run_gate windows-portable run_windows_portable
run_gate harmony-active-host bash "$ROOT/tools/check-harmony-core-bridge.sh"
run_gate android-capability-active zsh "$ROOT/tools/check-android-capability-active.sh"
run_gate android-intent-v2-active bash "$ROOT/tools/check-android-intent-v2-active.sh"
run_gate android-listener-active bash "$ROOT/tools/check-android-listener-active.sh"
run_gate android-input-ownership-active bash "$ROOT/tools/check-android-input-ownership-active.sh"
run_gate android-receiver-presentation-active bash "$ROOT/tools/check-android-receiver-presentation-active.sh"
run_gate android-standard-source-session-active bash "$ROOT/tools/check-android-standard-source-session-active.sh"
run_gate android-recovery-native-boundary bash "$ROOT/tools/check-android-recovery-native-boundary.sh"
run_gate android-ui-status zsh "$ROOT/tools/check-android-ui-status.sh"

if (( full == 1 )); then
  run_gate harmony-hap run_harmony_haps
  run_gate ipados-adapter zsh "$ROOT/tools/check-ipados-adapter.sh"
fi

printf '\nok: platform product gates passed (%s)\n' "$([[ $full == 1 ]] && printf full || printf host)"
