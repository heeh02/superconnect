#!/bin/zsh
# Production-only signed macOS app inspector. Test doubles have a separate driver and can never be
# enabled through this entrypoint.
PATH=/usr/bin:/bin:/usr/sbin:/sbin
export PATH
set -euo pipefail

ROOT="${0:A:h:h}"
for override_name in SC_PLIST_BUDDY SC_CODESIGN_BIN SC_PYTHON3 SC_XCRUN_BIN \
  SC_MAC_BEHAVIOR_CHECKER SC_MAC_BEHAVIOR_ARCHITECTURE \
  SC_MAC_RELEASE_IDENTITY_FIXTURE_SENTINEL SC_ARCH_BIN SC_LIPO_BIN SC_SHASUM_BIN; do
  if [[ -n "${(P)override_name:-}" ]]; then
    print -u2 -- "mac_identity_gate_tool_override_forbidden: $override_name"
    exit 65
  fi
done

typeset -r PLIST_BUDDY=/usr/libexec/PlistBuddy
typeset -r CODESIGN=/usr/bin/codesign
typeset -r SECURITY=/usr/bin/security
typeset -r PYTHON=/usr/bin/python3
typeset -r BEHAVIOR_CHECKER="$ROOT/tools/check-mac-core-abi-behavior.sh"
typeset -r BEHAVIOR_ARCHITECTURE="$(/usr/bin/uname -m)"
typeset -ra SYMBOL_INSPECTOR=("$ROOT/tools/with-apple-toolchain.sh" xcrun nm)
source "$ROOT/tools/lib/check-mac-release-identities-impl.zsh"
