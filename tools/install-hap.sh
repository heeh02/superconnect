#!/usr/bin/env bash
# Compatibility entrypoint for the receipt-bound private debug installer.
# Raw HAP installation is deliberately refused because it cannot produce source,
# signing, target-selection, version, launch, listener, or privacy evidence.
set -euo pipefail
DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [[ $# -eq 1 && "$1" != --* ]]; then
  echo "legacy_raw_hap_install_refused: use a canonical build-receipt-v1.json" >&2
  exit 2
fi
if [[ $# -eq 0 ]]; then
  echo "usage: tools/install-hap.sh --build-receipt ABS --target ID --output-dir ABS [--allow-downgrade]" >&2
  exit 2
fi

exec /usr/bin/python3 "$DIR/install-harmony-device-debug.py" "$@"
