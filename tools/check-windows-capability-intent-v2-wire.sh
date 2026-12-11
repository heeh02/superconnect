#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"

active_dir="$ROOT/.build/windows-intent-codecs-on"
cmake -S "$ROOT/windows" -B "$active_dir" \
  -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=OFF
cmake --build "$active_dir" --parallel \
  --target superconnect_windows_capability_intent_v2_wire_tests \
    superconnect_windows_capability_intent_profile_v2_wire_tests
ctest --test-dir "$active_dir" --output-on-failure \
  -R '^superconnect_windows_capability_intent(_profile)?_v2_wire_'

fallback_dir="$ROOT/.build/windows-intent-codecs-off"
fallback_log="$ROOT/.build/windows-intent-codecs-off.log"
cmake -E remove_directory "$fallback_dir"
if cmake -S "$ROOT/windows" -B "$fallback_dir" \
    -DSUPERCONNECT_BUILD_WINDOWS_PRODUCT=OFF \
    -DSUPERCONNECT_ENABLE_RUST_CORE=OFF >"$fallback_log" 2>&1; then
  print -u2 -- "windows_rust_off_unexpectedly_configured"
  exit 1
fi
if ! rg -Fq 'windows_rust_core_required' "$fallback_log"; then
  cat "$fallback_log" >&2
  print -u2 -- "windows_rust_off_failed_for_wrong_reason"
  exit 1
fi

print -- "ok: Windows intent/profile v2 codecs use Rust ABI; all Windows configurations require Rust"
