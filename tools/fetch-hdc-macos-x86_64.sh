#!/bin/zsh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUTPUT="${SC_HDC_OUTPUT_DIR:-$ROOT/mac/vendor/hdc/x86_64}"
LICENSE_OUTPUT="${SC_HDC_LICENSE_DIR:-$ROOT/mac/vendor/hdc/licenses}"

ARCHIVE_URL="https://contentcenter-drcn.dbankcdn.cn/pub_1/DevEcoSpace_1_900_9/e6/v3/4RASRrt8SJqF4yRAwZOlew/Ic5unB31QZCZBkRBZVa-qQ.zip"
ARCHIVE_SHA256="548db2c51667f8f81343edb0c830fd87a0b08e74d71a4b4baae83fef5243079b"
HDC_SHA256="72f33401ba8576c4c591d03394c98aa78c60511a15b5e3e6f22b3e59ada3b9ef"
LIBUSB_SHA256="e281cf0883d36e3a4b5c1b2c34f04218c6dd14709bd01aeeb11469b575a0ade8"

for tool in awk codesign curl ditto lipo otool shasum; do
  command -v "$tool" >/dev/null || {
    echo "missing required tool: $tool" >&2
    exit 1
  }
done

WORK="$(mktemp -d "${TMPDIR:-/tmp}/superconnect-hdc.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

ARCHIVE="$WORK/toolchains.zip"
UNPACKED="$WORK/unpacked"

echo "fetching official OpenHarmony SDK 6.1.0.31 toolchains for x86_64"
curl --fail-with-body --location --show-error --output "$ARCHIVE" "$ARCHIVE_URL"

actual_archive_sha="$(shasum -a 256 "$ARCHIVE" | awk '{print $1}')"
[[ "$actual_archive_sha" == "$ARCHIVE_SHA256" ]] || {
  echo "archive checksum mismatch: $actual_archive_sha" >&2
  exit 1
}

ditto -x -k "$ARCHIVE" "$UNPACKED"
SRC="$UNPACKED/toolchains"

for binary in hdc libusb_shared.dylib; do
  [[ -f "$SRC/$binary" ]] || {
    echo "archive is missing toolchains/$binary" >&2
    exit 1
  }
  [[ "$(lipo -archs "$SRC/$binary")" == "x86_64" ]] || {
    echo "unexpected architecture for $binary" >&2
    exit 1
  }
  codesign --verify --strict "$SRC/$binary"
  signature_info="$(codesign -dvvv "$SRC/$binary" 2>&1)"
  [[ "$signature_info" == *'Authority=Developer ID Application: OpenAtom Foundation (RVSQZNHQM5)'* ]] || {
      echo "unexpected signing authority for $binary" >&2
      exit 1
    }
done

actual_hdc_sha="$(shasum -a 256 "$SRC/hdc" | awk '{print $1}')"
actual_libusb_sha="$(shasum -a 256 "$SRC/libusb_shared.dylib" | awk '{print $1}')"
[[ "$actual_hdc_sha" == "$HDC_SHA256" ]] || {
  echo "HDC checksum mismatch: $actual_hdc_sha" >&2
  exit 1
}
[[ "$actual_libusb_sha" == "$LIBUSB_SHA256" ]] || {
  echo "libusb checksum mismatch: $actual_libusb_sha" >&2
  exit 1
}

otool -L "$SRC/hdc" | grep -q '@rpath/libusb_shared.dylib' || {
  echo "HDC does not use the expected adjacent libusb" >&2
  exit 1
}
if otool -L "$SRC/hdc" | grep -qE '/opt/homebrew|/usr/local'; then
  echo "HDC links to a build-machine library" >&2
  exit 1
fi

mkdir -p "$OUTPUT" "$LICENSE_OUTPUT"
cp "$SRC/hdc" "$SRC/libusb_shared.dylib" "$OUTPUT/"
cp "$SRC/NOTICE.txt" "$LICENSE_OUTPUT/OPENHARMONY-SDK-NOTICE.txt"
chmod 755 "$OUTPUT/hdc" "$OUTPUT/libusb_shared.dylib"

echo "installed x86_64 HDC 3.2.0c"
shasum -a 256 "$OUTPUT/hdc" "$OUTPUT/libusb_shared.dylib"
