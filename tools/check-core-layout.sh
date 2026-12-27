#!/bin/zsh
# Permanent structural boundary for the repository-level portable Rust core.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CORE_MANIFEST="$ROOT/core/Cargo.toml"
WINDOWS_CMAKE="$ROOT/windows/CMakeLists.txt"
CORE_FFI_BUILDER="$ROOT/tools/build-core-ffi.sh"
CORE_TARGET_GATE="$ROOT/tools/check-core-targets.sh"
fail=0

require() {
  local description="$1"
  shift
  if "$@"; then
    print -- "ok: $description"
  else
    print -u2 -- "core_layout: $description"
    fail=1
  fi
}

require "core/Cargo.toml exists" test -f "$CORE_MANIFEST"
if [[ -f "$CORE_MANIFEST" ]]; then
  require "core package is superconnect-core" \
    grep -Eq '^name[[:space:]]*=[[:space:]]*"superconnect-core"[[:space:]]*$' "$CORE_MANIFEST"
  require "core library is superconnect_core" \
    grep -Eq '^name[[:space:]]*=[[:space:]]*"superconnect_core"[[:space:]]*$' "$CORE_MANIFEST"
fi
require "windows/rust-core has been removed" test ! -d "$ROOT/windows/rust-core"
require "Windows CMake consumes root core" \
  grep -Fq '"${CMAKE_CURRENT_SOURCE_DIR}/../core/Cargo.toml"' "$WINDOWS_CMAKE"
require "Windows Rust CTest compatibility name is preserved" \
  grep -Fq 'NAME superconnect_windows_rust_core_tests' "$WINDOWS_CMAKE"
require "core FFI builder is executable" test -x "$CORE_FFI_BUILDER"
require "core target gate is executable" test -x "$CORE_TARGET_GATE"

# Match actual platform/runtime references, not ordinary domain words in comments
# such as "sockets" or "credential". Dependency crates are checked separately by
# check-core-targets.sh, while this guard catches direct API/path leakage.
forbidden='std::net::|tokio::|async_std::|mio::|smol::|socket2::|windows::|WinSock|MediaFoundation|Network\.framework|NWConnection|VideoToolbox|OH_AVCodec|Keychain|DPAPI|\b(HDC|ADB)\b|superconnect[_-]private'
if [[ ! -d "$ROOT/core/src" || ! -d "$ROOT/core/include" ]]; then
  print -u2 -- "core_layout: core source/include directories are missing"
  fail=1
elif ! command -v rg >/dev/null 2>&1; then
  print -u2 -- "core_layout: ripgrep is required to check the platform boundary"
  fail=1
elif rg --no-config -n -i -e "$forbidden" "$ROOT/core/src" "$ROOT/core/include"; then
  print -u2 -- "core_layout: base core contains a platform API or private UDP source"
  fail=1
else
  scan_exit=$?
  if (( scan_exit == 1 )); then
    print -- "ok: base core has no platform API or private UDP source"
  else
    print -u2 -- "core_layout: ripgrep scan failed with status $scan_exit"
    fail=1
  fi
fi

if [[ -x "$CORE_TARGET_GATE" ]]; then
  require "native dev-ffi target and dependency boundary" \
    bash "$CORE_TARGET_GATE" --host-only --profile dev-ffi
fi

if (( fail )); then
  exit 1
fi
