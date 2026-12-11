#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
test "$#" -ge 1 || {
  printf 'usage: %s PACKAGE_ROOT [inspection options]\n' "$0" >&2
  exit 64
}
package_root="$1"
shift
exec python3 "$ROOT/tools/commercial_runtime_sdk.py" \
  --inspect-root "$package_root" "$@"
