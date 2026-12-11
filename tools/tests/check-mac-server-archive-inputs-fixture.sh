#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-build-server-archives.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT

FIXTURE="$TMP/repository"
CORE="$TMP/server-core"
COMMERCIAL="$TMP/server-commercial"
RUNTIME="$TMP/server-runtime"
mkdir -p "$FIXTURE/mac/app" "$FIXTURE/release" "$FIXTURE/tools" \
  "$CORE" "$COMMERCIAL" "$RUNTIME/lib" "$RUNTIME/include" "$TMP/runtime-source"
cp "$ROOT/mac/build-app.sh" "$FIXTURE/mac/build-app.sh"
cp "$ROOT/mac/app/product-identities.conf" "$FIXTURE/mac/app/product-identities.conf"
cp "$ROOT/release/TOOLCHAINS.lock.json" "$FIXTURE/release/TOOLCHAINS.lock.json"
printf 'server core archive fixture\n' > "$CORE/libsuperconnect_core.a"
printf 'server commercial archive fixture\n' > "$COMMERCIAL/libsuperconnect_commercial.a"
printf 'server runtime archive fixture\n' > "$RUNTIME/lib/libcommercial_sdk_ffi.a"
printf 'server runtime header fixture\n' > "$RUNTIME/include/commercial_sdk.h"
printf '{"fixture":true}\n' > "$RUNTIME/build.json"

cat > "$FIXTURE/tools/build-mac-core-ffi.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
printf 'core builder called\n' >> "$SC_MAC_FFI_BUILDER_LOG"
exit 91
EOF
cat > "$FIXTURE/tools/build-mac-commercial-ffi.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
printf 'commercial builder called\n' >> "$SC_MAC_FFI_BUILDER_LOG"
exit 91
EOF
cat > "$FIXTURE/tools/build-commercial-runtime-sdk.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
printf 'runtime SDK builder called\n' >> "$SC_MAC_FFI_BUILDER_LOG"
exit 91
EOF
cat > "$FIXTURE/tools/with-apple-toolchain.sh" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ "${1:-}" == xcrun && "${2:-}" == swift && "${3:-}" == build ]] || exit 92
printf 'core=%s\ncommercial=%s\ngui=%s\nruntime-lib=%s\nruntime-include=%s\n' \
  "$SC_MAC_CORE_FFI_LIBRARY_PATH" "$SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH" \
  "$SC_MAC_GUI_COMPOSITION" "${SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH:-}" \
  "${SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH:-}" > "$SC_MAC_TOOLCHAIN_CAPTURE"
exit "${SC_MAC_TEST_EXIT:-73}"
EOF
cat > "$FIXTURE/tools/lipo" <<'EOF'
#!/usr/bin/env bash
set -eu
[[ "${1:-}" == -archs && $# == 2 ]] || exit 92
printf 'arm64 x86_64\n'
EOF
chmod +x "$FIXTURE/tools/"*

BASE_ENV=(
  "PATH=$FIXTURE/tools:${PATH:-/usr/bin:/bin}"
  "HOME=${HOME:-/tmp}"
  'SC_CODESIGN_IDENTITY=-'
  "SC_APP_PATH=$TMP/output/Superconnect.app"
  "SC_MAC_MODULE_CACHE_ROOT=$TMP/module-cache"
  "SC_MAC_FFI_BUILDER_LOG=$TMP/builders.log"
  "SC_MAC_TOOLCHAIN_CAPTURE=$TMP/toolchain.capture"
  'SC_MAC_TEST_EXIT=73'
)

fail() {
  printf 'mac_build_server_archives_fixture:%s\n' "$1" >&2
  exit 1
}

run_builder() {
  local output="$1" expected="$2"
  shift 2
  rm -f "$TMP/builders.log" "$TMP/toolchain.capture"
  set +e
  env -i "${BASE_ENV[@]}" "$@" "$FIXTURE/mac/build-app.sh" > "$output" 2>&1
  local actual=$?
  set -e
  [[ "$actual" -eq "$expected" ]] || {
    sed -n '1,120p' "$output" >&2
    fail "status expected=$expected actual=$actual"
  }
}

run_builder "$TMP/missing-core.log" 1 \
  "SC_MAC_CORE_FFI_LIBRARY_PATH=$TMP/missing-core" \
  "SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=$COMMERCIAL"
grep -Fq "mac_core_ffi_archive_missing: $TMP/missing-core/libsuperconnect_core.a" \
  "$TMP/missing-core.log" || fail missing_core_diagnostic
[[ ! -e "$TMP/builders.log" ]] || fail missing_core_invoked_builder

run_builder "$TMP/missing-commercial.log" 1 \
  "SC_MAC_CORE_FFI_LIBRARY_PATH=$CORE" \
  "SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=$TMP/missing-commercial"
grep -Fq "mac_commercial_ffi_archive_missing: $TMP/missing-commercial/libsuperconnect_commercial.a" \
  "$TMP/missing-commercial.log" || fail missing_commercial_diagnostic
[[ ! -e "$TMP/builders.log" ]] || fail missing_commercial_invoked_builder

run_builder "$TMP/valid.log" 73 \
  "SC_MAC_CORE_FFI_LIBRARY_PATH=$CORE" \
  "SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=$COMMERCIAL" \
  "SC_MAC_COMMERCIAL_RUNTIME_SDK_LIBRARY_PATH=$RUNTIME/lib" \
  "SC_MAC_COMMERCIAL_RUNTIME_SDK_INCLUDE_PATH=$RUNTIME/include"
[[ ! -e "$TMP/builders.log" ]] || fail invoked_rust_builder
grep -Fqx "core=$CORE" "$TMP/toolchain.capture" || fail core_path_not_forwarded
grep -Fqx "commercial=$COMMERCIAL" "$TMP/toolchain.capture" || fail commercial_path_not_forwarded
grep -Fqx 'gui=standard' "$TMP/toolchain.capture" || fail standard_composition_not_forwarded
grep -Fqx "runtime-lib=$RUNTIME/lib" "$TMP/toolchain.capture" || fail runtime_library_not_forwarded
grep -Fqx "runtime-include=$RUNTIME/include" "$TMP/toolchain.capture" || fail runtime_include_not_forwarded

run_builder "$TMP/runtime-source.log" 1 \
  "SC_MAC_CORE_FFI_LIBRARY_PATH=$CORE" \
  "SC_MAC_COMMERCIAL_FFI_LIBRARY_PATH=$COMMERCIAL" \
  "SC_MAC_COMMERCIAL_RUNTIME_SDK_SOURCE=$TMP/runtime-source"
grep -Fq 'mac_runtime_sdk_source_build_forbidden' "$TMP/runtime-source.log" || \
  fail runtime_source_diagnostic
[[ ! -e "$TMP/builders.log" ]] || fail runtime_source_invoked_builder

printf 'mac_build_server_archives_fixture_ok\n'
