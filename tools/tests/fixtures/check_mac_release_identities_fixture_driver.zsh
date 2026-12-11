#!/bin/zsh
# Explicit test-only entrypoint for the shared Mac release-identity implementation.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -euo pipefail

ROOT="${0:A:h:h:h:h}"
if (( $# < 4 )); then
  print -u2 -- "usage: $0 FAKE_CODESIGN FAKE_SECURITY FAKE_XCRUN FAKE_BEHAVIOR_CHECKER CHECKER_ARGS..."
  exit 64
fi
typeset -r CODESIGN="$1"
typeset -r SECURITY="$2"
typeset -r FAKE_XCRUN="$3"
typeset -r BEHAVIOR_CHECKER="$4"
shift 4
typeset -r PLIST_BUDDY=/usr/libexec/PlistBuddy
typeset -r PYTHON=/usr/bin/python3
typeset -r BEHAVIOR_ARCHITECTURE="$(/usr/bin/uname -m)"
typeset -ra SYMBOL_INSPECTOR=("$FAKE_XCRUN" nm)
source "$ROOT/tools/lib/check-mac-release-identities-impl.zsh"
