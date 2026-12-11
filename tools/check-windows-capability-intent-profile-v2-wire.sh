#!/bin/zsh
set -euo pipefail
exec "$(cd "$(dirname "$0")" && pwd)/check-windows-capability-intent-v2-wire.sh"
