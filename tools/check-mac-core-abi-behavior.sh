#!/bin/zsh
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -euo pipefail

for loader_variable in ${(k)parameters}; do
  case "$loader_variable" in
    DYLD_*|LD_*|LIBPATH|SHLIB_PATH) unset "$loader_variable" ;;
  esac
done
unset PYTHONHOME PYTHONPATH

ROOT="${0:A:h:h}"
PYTHON=/usr/bin/python3
LIPO=/usr/bin/lipo
ARCH_RUNNER=/usr/bin/arch
SHASUM=/usr/bin/shasum
OBSERVER_FLAG=--superconnect-core-abi-observe-v1

if (( $# < 2 )); then
  print -u2 -- "usage: $0 EXECUTABLE (arm64|x86_64)..."
  exit 64
fi
EXECUTABLE="$1"
shift
[[ -x "$EXECUTABLE" && -f "$EXECUTABLE" ]] || {
  print -u2 -- "mac_core_abi_executable_missing: $EXECUTABLE"
  exit 66
}
for tool in "$PYTHON" "$LIPO" "$ARCH_RUNNER" "$SHASUM"; do
  [[ -x "$tool" ]] || { print -u2 -- "mac_core_abi_tool_missing: $tool"; exit 69; }
done

# The hidden branch must precede every composition marker and AppKit lifecycle entry. This source
# gate pairs with the real process execution below; neither a symbol-only check nor a helper binary
# is accepted as evidence for the GUI executable.
"$PYTHON" -I - "$ROOT" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
entry = (root / "mac/Sources/superconnect-app/App/AppMain.swift").read_text()
command = (root / "mac/Sources/superconnect-app/App/MacCoreABIObserverCommand.swift").read_text()
wrapper = (root / "mac/Sources/SuperconnectCoreFFI/MacCoreABIObserver.c").read_text()
route = entry.index("MacCoreABIObserverCommand.runIfRequested()")
composition = entry.index("macStandardCompositionMarker()")
appkit = entry.index("let app = NSApplication.shared")
if not route < composition < appkit:
    raise SystemExit("mac_core_abi_observer_route_not_first")
for forbidden in ("import AppKit", "NSApplication.shared", "AppEnvironment("):
    if forbidden in command:
        raise SystemExit(f"mac_core_abi_observer_command_has_gui_dependency: {forbidden}")
if "sc_core_abi_observer_write_json_v1(output, &functions)" not in wrapper:
    raise SystemExit("mac_core_abi_wrapper_bypasses_shared_observer")
if "superconnect.core-abi-behavior-probe" in wrapper:
    raise SystemExit("mac_core_abi_wrapper_duplicates_json_contract")
PY

typeset -A requested_architectures
for architecture in "$@"; do
  [[ "$architecture" == arm64 || "$architecture" == x86_64 ]] || {
    print -u2 -- "mac_core_abi_architecture_invalid: $architecture"
    exit 64
  }
  [[ -z "${requested_architectures[$architecture]:-}" ]] || {
    print -u2 -- "mac_core_abi_architecture_duplicate: $architecture"
    exit 64
  }
  requested_architectures[$architecture]=1
done

hash_file() {
  "$SHASUM" -a 256 "$1" | /usr/bin/awk '{print $1}'
}

run_timed() {
  "$PYTHON" -I - "$@" <<'PY'
import os
import subprocess
import sys

try:
    completed = subprocess.run(
        sys.argv[1:],
        capture_output=True,
        timeout=15,
        env={
            **{
                key: value for key, value in os.environ.items()
                if not key.startswith(("DYLD_", "LD_"))
                and key not in {"LIBPATH", "SHLIB_PATH"}
            },
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
        },
    )
except subprocess.TimeoutExpired:
    print("mac_core_abi_runner_timeout", file=sys.stderr)
    raise SystemExit(124)
if completed.stdout or completed.stderr:
    sys.stdout.buffer.write(completed.stdout)
    sys.stderr.buffer.write(completed.stderr)
    raise SystemExit(125)
if completed.returncode < 0:
    raise SystemExit(128 - completed.returncode)
raise SystemExit(completed.returncode)
PY
}

before_hash="$(hash_file "$EXECUTABLE")"
WORK="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sc-mac-core-abi.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT

for architecture in "$@"; do
  "$LIPO" "$EXECUTABLE" -verify_arch "$architecture" >/dev/null 2>&1 || {
    print -u2 -- "mac_core_abi_executable_slice_missing: $architecture"
    exit 1
  }
  if ! "$ARCH_RUNNER" "-$architecture" /usr/bin/true >/dev/null 2>&1; then
    print -u2 -- "mac_core_abi_architecture_not_executable: $architecture"
    print -u2 -- "mac_core_abi_behavior_unproven: $architecture"
    exit 75
  fi

  set +e
  run_timed "$ARCH_RUNNER" "-$architecture" "$EXECUTABLE" "$OBSERVER_FLAG"
  missing_status=$?
  set -e
  [[ "$missing_status" == 64 ]] || {
    print -u2 -- "mac_core_abi_bad_args_did_not_fail_closed: architecture=$architecture status=$missing_status"
    exit 1
  }

  for malformed_prefix in "$OBSERVER_FLAG=$WORK/should-not-exist.json" \
    "$OBSERVER_FLAG-extra"; do
    set +e
    run_timed "$ARCH_RUNNER" "-$architecture" "$EXECUTABLE" "$malformed_prefix"
    prefix_status=$?
    set -e
    [[ "$prefix_status" == 64 && ! -e "$WORK/should-not-exist.json" ]] || {
      print -u2 -- \
        "mac_core_abi_prefix_did_not_fail_closed: architecture=$architecture status=$prefix_status"
      exit 1
    }
  done

  invalid_output="$WORK/$architecture.invalid.json"
  set +e
  run_timed "$ARCH_RUNNER" "-$architecture" "$EXECUTABLE" \
    "$OBSERVER_FLAG" "$invalid_output" extra
  extra_status=$?
  set -e
  [[ "$extra_status" == 64 && ! -e "$invalid_output" ]] || {
    print -u2 -- "mac_core_abi_extra_args_did_not_fail_closed: architecture=$architecture status=$extra_status"
    exit 1
  }

  output="$WORK/$architecture.json"
  print -rn -- 'untrusted-old-output' > "$output"
  run_timed "$ARCH_RUNNER" "-$architecture" "$EXECUTABLE" "$OBSERVER_FLAG" "$output"
  [[ "$(/usr/bin/stat -f '%Lp' "$output")" == 600 ]] || {
    print -u2 -- "mac_core_abi_output_mode_not_private: $architecture"
    exit 1
  }
  temporary_files=("$output".tmp.*(N))
  (( ${#temporary_files} == 0 )) || {
    print -u2 -- "mac_core_abi_temporary_output_leaked: $architecture"
    exit 1
  }
  "$PYTHON" -I "$ROOT/tools/core_abi_behavior_evidence.py" verify-probe \
    --probe-output "$output" --platform macos --architecture "$architecture"
  [[ "$(hash_file "$EXECUTABLE")" == "$before_hash" ]] || {
    print -u2 -- "mac_core_abi_executable_mutated_during_probe: $architecture"
    exit 1
  }
  print -- "ok: Mac executable raw canonical Core ABI behavior verified ($architecture)"
done
