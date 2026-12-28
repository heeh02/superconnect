#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-core-arch-fixture.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
clang_bin="$(command -v clang 2>/dev/null || true)"
source "$ROOT/tools/lib/rust-toolchain.sh"
sc_load_rust_toolchain "$ROOT"
rustc_bin="$(rustup which --toolchain "$SC_RUST_TOOLCHAIN_VERSION" rustc 2>/dev/null || true)"
rustc_host="$(rustup run "$SC_RUST_TOOLCHAIN_VERSION" rustc -vV 2>/dev/null | sed -n 's/^host: //p')"
rust_llvm_bin=""
if [[ -n "$rustc_bin" && -n "$rustc_host" ]]; then
  rustc_sysroot="$(dirname "$rustc_bin")/../lib/rustlib/$rustc_host/bin"
  if [[ -x "$rustc_sysroot/llvm-objdump" ]]; then
    rust_llvm_bin="$rustc_sysroot/llvm-objdump"
  fi
fi
objdump_bin="$(command -v llvm-objdump 2>/dev/null || true)"
[[ -n "$objdump_bin" ]] || objdump_bin="$rust_llvm_bin"
ar_bin="$(command -v ar 2>/dev/null || true)"
bash_bin="$(command -v bash 2>/dev/null || true)"
file_bin="$(command -v file 2>/dev/null || true)"
[[ -x "$clang_bin" && -x "$objdump_bin" && -x "$ar_bin" && -x "$bash_bin" && -x "$file_bin" ]] || {
  printf 'core_archive_apple_fixture_missing_tool: clang=%s llvm-objdump=%s ar=%s bash=%s file=%s\n' \
    "$clang_bin" "$objdump_bin" "$ar_bin" "$bash_bin" "$file_bin" >&2
  exit 1
}

# Build real cross-target objects. Retain both entries when two names collide.
machine_ar="$(command -v llvm-ar 2>/dev/null || printf '%s' "$ar_bin")"
printf 'int sc_arch_fixture(void) { return 1; }\n' > "$TMP/fixture.c"
for target in aarch64-linux-android x86_64-unknown-linux-gnu \
    x86_64-pc-windows-msvc aarch64-pc-windows-msvc; do
  mkdir "$TMP/$target"
  "$clang_bin" -target "$target" -c "$TMP/fixture.c" -o "$TMP/$target/member.o"
  "$machine_ar" rcs "$TMP/$target.a" "$TMP/$target/member.o"
done

verify_machine() {
  local expected="$1" target="$2" input="$3" status=0
  bash "$ROOT/tools/build-core-ffi.sh" --verify-archive "$input" \
    --target "$target" --profile ffi-release >"$TMP/machine.log" 2>&1 || status=$?
  if [[ "$expected" == pass && "$status" == 0 ]]; then
    grep -Fq "ok: archive target $target" "$TMP/machine.log" && return 0
  elif [[ "$expected" == fail && "$status" == 1 ]]; then
    grep -Fq "core_ffi_wrong_arch: $target" "$TMP/machine.log" && return 0
  fi
  cat "$TMP/machine.log" >&2
  printf 'core_archive_machine_fixture_failed: %s %s %s exit=%s\n' \
    "$expected" "$target" "$input" "$status" >&2
  exit 1
}

arm=aarch64-linux-android
x64=x86_64-unknown-linux-gnu
win=x86_64-pc-windows-msvc
win_arm=aarch64-pc-windows-msvc
for target in "$arm" "$x64" "$win" "$win_arm"; do
  verify_machine pass "$target" "$TMP/$target.a"
done
verify_machine pass aarch64-unknown-linux-ohos "$TMP/$arm.a"
verify_machine fail "$arm" "$TMP/$x64.a"
verify_machine fail "$win" "$TMP/$win_arm.a"
verify_machine fail "$win_arm" "$TMP/$win.a"
verify_machine fail "$x64" "$TMP/$win.a"
cp "$TMP/$x64.a" "$TMP/$arm/wrong.a"
verify_machine fail "$arm" "$TMP/$arm/wrong.a"
cp "$TMP/$x64/member.o" "$TMP/aarch64.o"
"$machine_ar" rcs "$TMP/wrong-label.a" "$TMP/aarch64.o"
verify_machine fail "$arm" "$TMP/wrong-label.a"
"$machine_ar" rcs "$TMP/mixed.a" "$TMP/$arm/member.o" "$TMP/aarch64.o"
verify_machine fail "$arm" "$TMP/mixed.a"
SC_CORE_OBJDUMP_BIN=/bin/false verify_machine fail "$arm" "$TMP/mixed.a"
"$machine_ar" qc "$TMP/repeated.a" "$TMP/$arm/member.o" "$TMP/$x64/member.o"
[[ "$("$machine_ar" t "$TMP/repeated.a" | grep -cx member.o)" == 2 ]]
verify_machine fail "$arm" "$TMP/repeated.a"
"$machine_ar" qc "$TMP/repeated.lib" "$TMP/$win/member.o" "$TMP/$win_arm/member.o"
verify_machine fail "$win" "$TMP/repeated.lib"
python3 - "$TMP" "$arm" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
original = (root / sys.argv[2] / "member.o").read_bytes()
for name, offset, field in [("unknown", 18, 0), ("linked", 16, 3), ("class32", 4, 1)]:
    data = bytearray(original)
    data[offset] = field
    (root / (name + ".o")).write_bytes(data)
(root / "truncated.o").write_bytes(original[:64])
PY
for kind in unknown linked class32 truncated; do
  # Broken headers must reach the verifier. Index generation would parse and reject them first.
  "$machine_ar" qcS "$TMP/$kind.a" "$TMP/$arm/member.o" "$TMP/$kind.o"
  verify_machine fail "$arm" "$TMP/$kind.a"
done
printf 'core_archive_machine_fixture_real_elf_coff_ok\n'

apple_tool_bin="$TMP/apple-tool-bin"
mkdir -p "$apple_tool_bin"
for command in awk basename cat clang clang++ chmod dirname git grep mkdir mktemp python3 rm sed sort tr; do
  path="$(command -v "$command" 2>/dev/null || true)"
  [[ -x "$path" ]] || {
    printf 'core_archive_apple_fixture_missing_tool: %s\n' "$command" >&2
    exit 1
  }
  ln -s "$path" "$apple_tool_bin/$command"
done
ln -s "$bash_bin" "$apple_tool_bin/bash"
ln -s "$ar_bin" "$apple_tool_bin/ar"
ln -s "$file_bin" "$apple_tool_bin/file"
ln -s "$objdump_bin" "$apple_tool_bin/llvm-objdump"
printf 'int superconnect_apple_fixture(void) { return 0; }\n' > "$TMP/apple-fixture.c"
for target_spec in \
  'macos:aarch64-apple-darwin' \
  'ios:aarch64-apple-ios' \
  'ios-simulator-arm64:aarch64-apple-ios-simulator' \
  'ios-simulator-x86_64:x86_64-apple-ios-simulator'; do
  name="${target_spec%%:*}"
  target="${target_spec#*:}"
  if ! "$clang_bin" -target "$target" -c "$TMP/apple-fixture.c" \
      -o "$TMP/$name.o" >"$TMP/$name-clang.log" 2>&1; then
    cat "$TMP/$name-clang.log" >&2
    printf 'core_archive_apple_fixture_target_failed: %s\n' "$target" >&2
    exit 1
  fi
  "$ar_bin" rcs "$TMP/$name.a" "$TMP/$name.o"
done

verify_apple_archive() {
  local archive="$1" target="$2" expected="$3" label="$4" status
  if env -u SC_CORE_OBJDUMP_BIN -u SC_CORE_AR_BIN -u SC_CORE_FILE_BIN \
      PATH="$apple_tool_bin" "$bash_bin" "$ROOT/tools/build-core-ffi.sh" \
      --verify-archive "$archive" --target "$target" --profile ffi-release \
      >"$TMP/$label.log" 2>&1; then
    status=0
  else
    status=$?
  fi
  if [[ "$expected" == pass ]]; then
    [[ "$status" == 0 ]] || { cat "$TMP/$label.log" >&2; exit 1; }
    grep -Fq "ok: archive target $target" "$TMP/$label.log" || {
      cat "$TMP/$label.log" >&2
      exit 1
    }
  else
    [[ "$status" != 0 ]] || {
      printf 'core_archive_apple_fixture_accepted_wrong_platform: %s:%s\n' "$archive" "$target" >&2
      exit 1
    }
    grep -Eq 'core_ffi_wrong_apple_platform:|core_ffi_wrong_arch:' "$TMP/$label.log" || {
      cat "$TMP/$label.log" >&2
      exit 1
    }
  fi
}

verify_apple_archive "$TMP/macos.a" aarch64-apple-darwin pass macos-pass
verify_apple_archive "$TMP/macos.a" aarch64-apple-ios fail macos-as-ios
verify_apple_archive "$TMP/ios.a" aarch64-apple-ios pass ios-pass
verify_apple_archive "$TMP/ios.a" aarch64-apple-darwin fail ios-as-macos
verify_apple_archive "$TMP/ios-simulator-arm64.a" aarch64-apple-ios-sim pass ios-simulator-arm64-pass
verify_apple_archive "$TMP/ios-simulator-arm64.a" aarch64-apple-ios fail ios-simulator-arm64-as-ios
verify_apple_archive "$TMP/ios-simulator-x86_64.a" x86_64-apple-ios pass ios-simulator-x86-pass
verify_apple_archive "$TMP/ios-simulator-x86_64.a" aarch64-apple-ios fail ios-simulator-x86-as-ios
printf 'core_archive_apple_fixture_real_macho_ok clang=%s llvm-objdump=%s\n' \
  "$clang_bin" "$objdump_bin"
printf 'core_archive_architecture_fixture_ok\n'
