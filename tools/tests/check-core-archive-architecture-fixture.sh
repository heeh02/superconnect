#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/sc-core-arch-fixture.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
archive="$TMP/libsuperconnect_core.a"
touch "$archive"

cat > "$TMP/objdump-aarch64" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' \
  'member.o: file format elf64-little' \
  'architecture: aarch64'
EOF
cat > "$TMP/objdump-x86" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' \
  'member.o: file format elf64-little' \
  'architecture: i386:x86-64'
EOF
chmod +x "$TMP/objdump-aarch64" "$TMP/objdump-x86"

SC_CORE_OBJDUMP_BIN="$TMP/objdump-aarch64" \
  bash "$ROOT/tools/build-core-ffi.sh" --verify-archive "$archive" \
    --target aarch64-linux-android --profile ffi-release \
  | grep -Fq 'ok: archive target aarch64-linux-android'

if SC_CORE_OBJDUMP_BIN="$TMP/objdump-x86" \
  bash "$ROOT/tools/build-core-ffi.sh" --verify-archive "$archive" \
    --target aarch64-linux-android --profile ffi-release \
    >"$TMP/wrong.log" 2>&1; then
  printf 'core_architecture_fixture_accepted_wrong_machine\n' >&2
  exit 1
fi
grep -Fq 'core_ffi_wrong_arch: aarch64-linux-android' "$TMP/wrong.log"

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
