#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-runtime-package.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/repo/mac/app" "$WORK/repo/release" "$WORK/repo/tools" "$WORK/core" "$WORK/commercial" "$WORK/sdk/lib" "$WORK/sdk/include"
cp "$ROOT/mac/build-app.sh" "$WORK/repo/mac/"
cp "$ROOT/mac/app/product-identities.conf" "$WORK/repo/mac/app/"
cp "$ROOT/release/TOOLCHAINS.lock.json" "$WORK/repo/release/"
touch "$WORK/core/libsuperconnect_core.a" "$WORK/commercial/libsuperconnect_commercial.a" "$WORK/sdk/lib/libcommercial_sdk_ffi.a" "$WORK/sdk/include/commercial_sdk.h" "$WORK/sdk/build.json"
cp "$ROOT/mac/Tests/SuperconnectMacPlatformTests/commercial-runtime-config.json" "$WORK/runtime.json"
printf '#!/bin/sh\nprintf "arm64 x86_64\\n"\n' > "$WORK/repo/tools/lipo"
printf '#!/bin/sh\nprintf "swift-reached\\n"\nexit 73\n' > "$WORK/repo/tools/with-apple-toolchain.sh"
chmod +x "$WORK/repo/tools/"*
run_case() {
  local name="$1" expected="$2"; shift 2
  set +e
  env -i PATH="$WORK/repo/tools:/usr/bin:/bin:/usr/sbin:/sbin" HOME="$WORK" \
    SC_CODESIGN_IDENTITY=- SC_APP_PATH="$WORK/Superconnect.app" \
    SC_MAC_CORE_FFI_LIBRARY_PATH="$WORK/core" SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH="$WORK/commercial" \
    SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH="$WORK/sdk/lib" \
    SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH="$WORK/sdk/include" \
    "$@" /bin/zsh "$WORK/repo/mac/build-app.sh" > "$WORK/$name.log" 2>&1
  local status=$?
  set -e
  if [[ "$status" != "$expected" ]]; then cat "$WORK/$name.log"; echo "$name expected=$expected actual=$status"; exit 1; fi
}
run_case missing 1
grep -q mac_runtime_sdk_requires_runtime_config "$WORK/missing.log"
run_case supplied 73 SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH="$WORK/runtime.json"
grep -q swift-reached "$WORK/supplied.log"
run_case legacy 73 SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH= SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH=
grep -q 'retaining legacy composition' "$WORK/legacy.log"
run_case config_without_sdk 1 SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH= SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH= SC_MAC_COMMERCIAL_RUNTIME_CONFIG_PATH="$WORK/runtime.json"
grep -q mac_runtime_config_requires_runtime_sdk "$WORK/config_without_sdk.log"
set +e
env -i PATH=/usr/bin:/bin /bin/zsh "$WORK/repo/mac/build-app.sh" --dist > "$WORK/dist.log" 2>&1
status=$?
set -e
[[ "$status" == 1 ]]
grep -q mac_formal_runtime_config_required "$WORK/dist.log"
echo mac_runtime_package_inputs:PASS
