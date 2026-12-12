#!/bin/sh
set -eu

root=$(CDPATH= cd -- "$(dirname "$0")/.." && pwd)
: "${SC_IPADOS_CORE_ARCHIVE:?set SC_IPADOS_CORE_ARCHIVE to the canonical Rust archive}"
: "${SC_IPADOS_CORE_RECEIPT:?set SC_IPADOS_CORE_RECEIPT to the archive receipt}"
: "${SC_IPADOS_CORE_ABI_MANIFEST:?set SC_IPADOS_CORE_ABI_MANIFEST to the ABI manifest}"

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
