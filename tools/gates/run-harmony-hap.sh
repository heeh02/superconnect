#!/usr/bin/env bash
# Toolchain authority: release/TOOLCHAINS.lock.json
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEVECO="${SC_DEVECO_HOME:-}"
if [[ -z "$DEVECO" ]]; then
  printf 'harmony_hap_not_executed: SC_DEVECO_HOME is unset\n' >&2
  exit 73
fi

if [[ -x "$DEVECO/tools/hvigor/bin/hvigorw" ]]; then
  HVIGOR="$DEVECO/tools/hvigor/bin/hvigorw"
  NODE_BIN="$DEVECO/tools/node/bin"
elif [[ -x "$DEVECO/bin/hvigorw" ]]; then
  HVIGOR="$DEVECO/bin/hvigorw"
  NODE_BIN="$DEVECO/tool/node/bin"
else
  printf 'harmony_hap_not_executed: hvigorw missing at Studio or CLI path under %s\n' "$DEVECO" >&2
  exit 73
fi

if [[ -n "${JAVA_HOME:-}" ]]; then
  JAVA_HOME_PATH="$JAVA_HOME"
else
  JAVA_HOME_PATH="$DEVECO/jbr/Contents/Home"
fi
SDK_HOME="$DEVECO/sdk"
if [[ ! -d "$JAVA_HOME_PATH" || ! -x "$JAVA_HOME_PATH/bin/java" ||
      ! -d "$NODE_BIN" || ! -x "$NODE_BIN/node" || ! -d "$SDK_HOME" ]]; then
  printf 'harmony_hap_not_executed: incomplete Harmony toolchain at %s\n' "$DEVECO" >&2
  exit 73
fi

# The type package is tracked, while ohpm materializes the exact ignored link and installation lock.
# Treat their absence as a missing build input: a partial hand-made install emits misleading NAPI or
# "dependency not installed" warnings and is not an executable release gate.
NAPI_PACKAGE="$ROOT/harmony/entry/src/main/cpp/types/libsuperconnect"
NAPI_LINK_PARENT="$ROOT/harmony/entry/oh_modules"
NAPI_LINK="$NAPI_LINK_PARENT/libsuperconnect.so"
NAPI_LINK_TARGET='../src/main/cpp/types/libsuperconnect'
DEPENDENCY_INSTALL_LOCK="$ROOT/harmony/oh_modules/.ohpm/lock.json5"
if [[ ! -f "$NAPI_PACKAGE/index.d.ts" || -L "$NAPI_PACKAGE/index.d.ts" ||
      ! -f "$NAPI_PACKAGE/oh-package.json5" || -L "$NAPI_PACKAGE/oh-package.json5" ]]; then
  printf 'harmony_hap_failed: canonical NAPI type package is unavailable\n' >&2
  exit 1
fi
if [[ ! -d "$NAPI_LINK_PARENT" || -L "$NAPI_LINK_PARENT" ||
      ! -L "$NAPI_LINK" || "$(readlink "$NAPI_LINK")" != "$NAPI_LINK_TARGET" ||
      ! -f "$DEPENDENCY_INSTALL_LOCK" || -L "$DEPENDENCY_INSTALL_LOCK" ]]; then
  printf 'harmony_hap_not_executed: installed Harmony dependencies are unavailable\n' >&2
  exit 73
fi

BUILD_LOG="$(mktemp "${TMPDIR:-/tmp}/sc-harmony-hap-build.XXXXXX")"
trap 'rm -f "$BUILD_LOG"' EXIT
set +e
(
  export JAVA_HOME="$JAVA_HOME_PATH"
  export DEVECO_SDK_HOME="$SDK_HOME"
  export PATH="$NODE_BIN:${HVIGOR%/*}:$PATH"
  cd "$ROOT/harmony"
  "$HVIGOR" --no-daemon clean assembleHap -p product=default -p buildMode=debug
) 2>&1 | tee "$BUILD_LOG"
build_status=("${PIPESTATUS[@]}")
set -e
if (( build_status[0] != 0 )); then
  exit "${build_status[0]}"
fi
if (( build_status[1] != 0 )); then
  printf 'harmony_hap_failed: build log capture failed\n' >&2
  exit 1
fi
if grep -Fq 'ArkTS:WARN' "$BUILD_LOG"; then
  printf 'harmony_hap_failed: ArkTS warnings are forbidden\n' >&2
  exit 1
fi
if grep -Fq "has dependency which is not installed at its oh-package.json5" "$BUILD_LOG"; then
  printf 'harmony_hap_failed: Harmony dependency warnings are forbidden\n' >&2
  exit 1
fi

HAP="$ROOT/harmony/entry/build/default/outputs/default/superconnect-standard-unsigned.hap"
if [[ ! -f "$HAP" ]]; then
  printf 'harmony_hap_failed: expected artifact missing: %s\n' "$HAP" >&2
  exit 1
fi
zsh "$ROOT/tools/check-harmony-product-compositions.sh" "$HAP"
printf 'harmony_hap_host_gate_ok artifact=%s\n' "$HAP"
