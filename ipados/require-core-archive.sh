#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
: "${SC_IPADOS_CORE_ARCHIVE:?set SC_IPADOS_CORE_ARCHIVE to the canonical Rust archive}"
: "${SC_IPADOS_CORE_RECEIPT:?set SC_IPADOS_CORE_RECEIPT to the archive receipt}"
: "${SC_IPADOS_CORE_ABI_MANIFEST:?set SC_IPADOS_CORE_ABI_MANIFEST to the ABI manifest}"
: "${SC_IPADOS_COMMERCIAL_ARCHIVE:?set SC_IPADOS_COMMERCIAL_ARCHIVE to the commercial verifier archive}"

case "${PLATFORM_NAME:-}:${CURRENT_ARCH:-}" in
  iphoneos:arm64) target=aarch64-apple-ios ;;
  iphonesimulator:arm64) target=aarch64-apple-ios-sim ;;
  iphonesimulator:x86_64) target=x86_64-apple-ios ;;
  *) printf 'ipados_core_archive_unsupported_build:%s:%s\n' \
       "${PLATFORM_NAME:-missing}" "${CURRENT_ARCH:-missing}" >&2; exit 65 ;;
esac

"$root/tools/build-core-ffi.sh" --verify-archive "$SC_IPADOS_CORE_ARCHIVE" \
  --target "$target" --profile ffi-release --variant full
env -u DEVELOPER_DIR python3 "$root/tools/core_ffi_receipt.py" verify \
  --receipt "$SC_IPADOS_CORE_RECEIPT" --archive "$SC_IPADOS_CORE_ARCHIVE" \
  --abi-manifest "$SC_IPADOS_CORE_ABI_MANIFEST" \
  --target "$target" --profile ffi-release --variant full --require-clean
cp "$SC_IPADOS_CORE_ARCHIVE" "$DERIVED_FILE_DIR/libsuperconnect_core.a"
[[ -f "$SC_IPADOS_COMMERCIAL_ARCHIVE" && ! -L "$SC_IPADOS_COMMERCIAL_ARCHIVE" ]] || {
  printf 'ipados_commercial_archive_missing_or_unsafe\n' >&2; exit 1
}
rust_sysroot=$("$root/tools/with-rust-toolchain.sh" rustc --print sysroot)
rust_host=$("$root/tools/with-rust-toolchain.sh" rustc -vV | sed -n 's/^host: //p')
llvm_nm="$rust_sysroot/lib/rustlib/$rust_host/bin/llvm-nm"
"$llvm_nm" -gj --defined-only "$SC_IPADOS_COMMERCIAL_ARCHIVE" 2>/dev/null | \
  grep -qx '_sc_commercial_grant_verify_v1' || {
  printf 'ipados_commercial_verify_symbol_missing\n' >&2; exit 1
}
cp "$SC_IPADOS_COMMERCIAL_ARCHIVE" "$DERIVED_FILE_DIR/libsuperconnect_commercial.a"
