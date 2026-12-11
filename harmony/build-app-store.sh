#!/bin/zsh
# Build one clean-HEAD local-bound Harmony release dossier. This is not Store evidence.
set -euo pipefail
unset SC_HARMONY_STORE_PASSWORD SC_HARMONY_KEY_PASSWORD

HERE="${0:A:h}"
ROOT="${HERE:h}"
TOOLCHAIN_LOCK="$ROOT/release/TOOLCHAINS.lock.json"
[[ -f "$TOOLCHAIN_LOCK" && ! -L "$TOOLCHAIN_LOCK" ]] || {
  print -u2 -- 'harmony_release_toolchain_lock_missing'; exit 1
}
SOURCE_SHA="${SC_HARMONY_RELEASE_SOURCE_SHA:?set exact clean HEAD SHA}"
[[ "$(/usr/bin/git -C "$ROOT" rev-parse HEAD </dev/null)" == "$SOURCE_SHA" ]] || {
  print -u2 -- 'harmony_release_source_sha_not_head'; exit 1
}
[[ -z "$(/usr/bin/git -C "$ROOT" status --porcelain=v1 --untracked-files=all </dev/null)" ]] || {
  print -u2 -- 'harmony_release_source_not_clean'; exit 1
}
OUTPUT_DIR="${SC_HARMONY_RELEASE_OUTPUT_DIR:?set a new private output directory path}"
CERTIFICATE="${SC_HARMONY_RELEASE_CERTIFICATE:?set absolute release .cer path}"
PROVISION="${SC_HARMONY_RELEASE_PROVISION:?set absolute AppGallery release .p7b path}"
STORE="${SC_HARMONY_RELEASE_STORE:?set absolute release .p12 path}"
ALIAS="${SC_HARMONY_RELEASE_KEY_ALIAS:?set non-debug release key alias}"
EXPECTED_LEAF="${SC_HARMONY_RELEASE_EXPECTED_CERT_SHA256:?set pinned leaf SHA-256}"
DEVECO="${SC_DEVECO_HOME:-/Applications/DevEco-Studio.app/Contents}"
DEPENDENCY_CACHE="${SC_HARMONY_RELEASE_DEPENDENCY_CACHE:-$ROOT/harmony/oh_modules}"
HVIGOR_CACHE="${SC_HARMONY_HVIGOR_USER_HOME:-$ROOT/.build/hvigor-user-home-2}"
/usr/bin/python3 "$ROOT/tools/build-harmony-release.py" \
  --repository "$ROOT" \
  --source-sha "$SOURCE_SHA" \
  --output-dir "$OUTPUT_DIR" \
  --certificate "$CERTIFICATE" \
  --provision "$PROVISION" \
  --store "$STORE" \
  --alias "$ALIAS" \
  --expected-leaf-sha256 "$EXPECTED_LEAF" \
  --deveco "$DEVECO" \
  --dependency-cache "$DEPENDENCY_CACHE" \
  --hvigor-cache "$HVIGOR_CACHE"
/usr/bin/python3 "$ROOT/tools/verify-harmony-release-dossier.py" --dossier "$OUTPUT_DIR"
