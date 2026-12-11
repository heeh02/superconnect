#!/bin/zsh
set -euo pipefail

ROOT="${0:A:h:h}"
MANIFEST="$ROOT/commercial/rust/Cargo.toml"
TARGET="$ROOT/.build/commercial-rust"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-commercial-license.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

"$ROOT/tools/with-rust-toolchain.sh" cargo fmt --manifest-path "$MANIFEST" -- --check
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo test --locked \
  --manifest-path "$MANIFEST"
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo clippy --locked \
  --manifest-path "$MANIFEST" --all-targets -- -D warnings
generated_vector="$WORK/sc-license-v1.json"
CARGO_TARGET_DIR="$TARGET" "$ROOT/tools/with-rust-toolchain.sh" cargo run --quiet --locked \
  --manifest-path "$MANIFEST" --example generate_test_vector > "$generated_vector"
/usr/bin/diff -u "$ROOT/commercial/test-vectors/sc-license-v1.json" "$generated_vector"
case "$(uname -s):$(uname -m)" in
  Darwin:arm64)
    ffi_target=aarch64-apple-darwin
    verify_symbol=_sc_commercial_grant_verify_v1
    ;;
  Darwin:x86_64)
    ffi_target=x86_64-apple-darwin
    verify_symbol=_sc_commercial_grant_verify_v1
    ;;
  Linux:x86_64)
    ffi_target=x86_64-unknown-linux-gnu
    verify_symbol=sc_commercial_grant_verify_v1
    ;;
  *) print -u2 -- "commercial_license:unsupported-host"; exit 1 ;;
esac
archive_dir="$("$ROOT/tools/build-commercial-ffi.sh" --target "$ffi_target")"
archive="$archive_dir/libsuperconnect_commercial.a"
[[ -f "$archive" ]] || {
  print -u2 -- "commercial_license:archive-missing"
  exit 1
}
symbols="$WORK/symbols.txt"
rust_sysroot="$("$ROOT/tools/with-rust-toolchain.sh" rustc --print sysroot)"
rust_host="$("$ROOT/tools/with-rust-toolchain.sh" rustc -vV | sed -n 's/^host: //p')"
llvm_nm="$rust_sysroot/lib/rustlib/$rust_host/bin/llvm-nm"
[[ -x "$llvm_nm" ]] || {
  print -u2 -- "commercial_license:pinned-llvm-nm-missing"
  exit 1
}
"$llvm_nm" -gj --defined-only "$archive" 2>/dev/null | LC_ALL=C sort -u > "$symbols"
[[ "$(rg -xcF "$verify_symbol" "$symbols")" == 1 ]] || {
  print -u2 -- "commercial_license:verify-symbol"
  exit 1
}
if rg -n '^_?sc_(?:record|session|secure_connection|capability|frame)_' "$symbols"; then
  print -u2 -- "commercial_license:core-symbol-leak"
  exit 1
fi

if rg -n '(?:[¥￥]|\bCNY\b|priceMinor|supporter-6|all-device-66|custom-request-666|66600|6600)' \
  "$ROOT/commercial/rust/src" "$ROOT/commercial/include"; then
  print -u2 -- "commercial_license:price-or-sku-authority-in-verifier"
  exit 1
fi

cc="${CC:-clang}"
cxx="${CXX:-clang++}"
command -v "$cc" >/dev/null 2>&1 || {
  print -u2 -- "commercial_license:c-compiler-missing"
  exit 1
}
command -v "$cxx" >/dev/null 2>&1 || {
  print -u2 -- "commercial_license:cxx-compiler-missing"
  exit 1
}

"$cc" -std=c11 -Wall -Wextra -Werror \
  -I "$ROOT/commercial/include" -c "$ROOT/commercial/tests/abi_smoke.c" -o "$WORK/abi-c.o"
"$cxx" -std=c++17 -Wall -Wextra -Werror \
  -I "$ROOT/commercial/include" -c "$ROOT/commercial/tests/abi_smoke.cpp" -o "$WORK/abi-cpp.o"

python3 "$ROOT/tools/check-commercial-offerings.py"
print -- "commercial_license:PASS:es256:device-bound:bounded-grace:core-isolated"
