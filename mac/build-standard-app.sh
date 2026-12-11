#!/bin/zsh
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail
cd "$(dirname "$0")"
SC_PRODUCT_EDITION=standard SC_MAC_GUI_COMPOSITION=standard exec ./build-app.sh "$@"
