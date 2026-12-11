#!/bin/zsh
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"

node --experimental-transform-types --no-warnings \
  "$root/harmony/entry/src/test/AppGalleryUpdateFixture.mjs"
