#!/bin/zsh
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -euo pipefail

ROOT="${0:A:h:h:h}"
PYTHON=/usr/bin/python3
WORK="$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/sc-mac-core-abi-fixture.XXXXXX")"
trap '/bin/rm -rf "$WORK"' EXIT
ARCHITECTURE="$(/usr/bin/uname -m)"
[[ "$ARCHITECTURE" == arm64 || "$ARCHITECTURE" == x86_64 ]] || {
  print -u2 -- "mac_core_abi_fixture_architecture_unknown: $ARCHITECTURE"
  exit 75
}

REPORT="$WORK/probe.json"
"$PYTHON" -I - "$ROOT/qa/contracts/core-abi-behavior-v1.vector.json" \
  "$ARCHITECTURE" "$REPORT" <<'PY'
import json
from pathlib import Path
import sys

vector = json.loads(Path(sys.argv[1]).read_text())
document = {
    "contract": vector["probeContract"],
    "platform": "macos",
    "architecture": sys.argv[2],
    "observations": vector["observations"],
}
Path(sys.argv[3]).write_text(json.dumps(document, separators=(",", ":")) + "\n")
PY

RUNNER="$WORK/mac-core-abi-fixture-runner"
"$ROOT/tools/with-apple-toolchain.sh" xcrun clang -std=c11 -Wall -Wextra -Werror \
  "$ROOT/tools/tests/fixtures/mac_core_abi_behavior_runner.c" -o "$RUNNER"

MALICIOUS_PYTHON="$WORK/python-injection"
/bin/mkdir -p "$MALICIOUS_PYTHON"
print -r -- 'from pathlib import Path
Path("'$WORK'/python-environment-was-trusted").write_text("unsafe")' \
  > "$MALICIOUS_PYTHON/sitecustomize.py"

POISONED_PATH="$WORK/path-poison"
POISONED_PATH_MARKER="$WORK/poisoned-path-tool-was-trusted"
/bin/mkdir -p "$POISONED_PATH"
for tool in dirname awk mktemp stat rm python python3; do
  print -r -- '#!/bin/sh
/usr/bin/touch "'$POISONED_PATH_MARKER'"
exit 90' > "$POISONED_PATH/$tool"
  /bin/chmod +x "$POISONED_PATH/$tool"
done

/usr/bin/env \
  PATH="$POISONED_PATH" \
  DYLD_LIBRARY_PATH=/must/not/reach/final-executable \
  LD_PRELOAD=/must/not/reach/final-executable \
  LD_FAKE_INJECTION=/must/not/reach/final-executable \
  LIBPATH=/must/not/reach/final-executable \
  SHLIB_PATH=/must/not/reach/final-executable \
  PYTHONPATH="$MALICIOUS_PYTHON" \
  PYTHONHOME=/must/not/control/python \
  SC_PYTHON3=/bin/false \
  SC_ARCH_BIN=/bin/false \
  SC_LIPO_BIN=/bin/false \
  SC_SHASUM_BIN=/bin/false \
  SC_MAC_CORE_ABI_FIXTURE_JSON="$REPORT" \
  "$ROOT/tools/check-mac-core-abi-behavior.sh" "$RUNNER" "$ARCHITECTURE"

[[ ! -e "$WORK/python-environment-was-trusted" ]] || {
  print -u2 -- "mac_core_abi_fixture_python_environment_was_trusted"
  exit 1
}
[[ ! -e "$POISONED_PATH_MARKER" ]] || {
  print -u2 -- "mac_core_abi_fixture_poisoned_path_tool_was_trusted"
  exit 1
}
print -- "ok: Mac Core ABI runner fixes tools/PATH and sanitizes loader/Python environments"
