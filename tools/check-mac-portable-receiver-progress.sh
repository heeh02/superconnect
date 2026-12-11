#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MAC="$ROOT/mac"
RUNTIME="$MAC/Sources/SuperconnectCore/PortableReceiverProgressRuntime.swift"
CODEC="$MAC/Sources/SuperconnectCore/PortableReceiverProgressCodec.swift"
TYPES="$MAC/Sources/SuperconnectCore/PortableReceiverProgressTypes.swift"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/sc-mac-receiver-progress.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

for source in "$RUNTIME" "$CODEC" "$TYPES"; do
    [[ -f "$source" ]] || {
        printf 'mac_receiver_progress_source_missing: %s\n' "$source" >&2
        exit 1
    }
done

if rg -n 'import (AppKit|AVFoundation|CoreMedia|CoreVideo|Network|SwiftUI)|CVPixelBuffer|CMSampleBuffer|VTDecompression|NWConnection|DispatchQueue|Thread|Task[<{(]' \
    "$RUNTIME" "$CODEC" "$TYPES"; then
    printf 'mac_receiver_progress_platform_or_thread_capability_leaked\n' >&2
    exit 1
fi

if rg -n 'PortableReceiverProgressRuntime' \
    "$MAC/Sources/superconnect-app" \
    "$MAC/Sources/SuperconnectProducer"; then
    printf 'mac_receiver_progress_premature_product_integration\n' >&2
    exit 1
fi
MEDIA_RUNTIME="$MAC/Sources/SuperconnectPrivateReverseSink/MacReceiverMediaRuntime.swift"
grep -Fq 'PortableReceiverProgressRuntime(' "$MEDIA_RUNTIME" || {
    printf 'mac_receiver_progress_private_media_driver_missing\n' >&2
    exit 1
}
if rg -l 'PortableReceiverProgressRuntime' \
    "$MAC/Sources/SuperconnectPrivateReverseSink" | grep -Fvx "$MEDIA_RUNTIME"; then
    printf 'mac_receiver_progress_private_driver_not_single_owner\n' >&2
    exit 1
fi

missing_log="$WORK/missing-archive.log"
if SC_MAC_CORE_FFI_LIBRARY_PATH="$WORK/missing-core" \
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift package \
    --disable-sandbox \
    --package-path "$MAC" dump-package > /dev/null 2> "$missing_log"; then
    printf 'mac_receiver_progress_active_build_accepted_missing_archive\n' >&2
    exit 1
fi
grep -Fq 'mac_canonical_rust_core_required' "$missing_log" || {
    printf 'mac_receiver_progress_missing_archive_diagnostic_absent\n' >&2
    exit 1
}

archive_dir="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
SC_MAC_CORE_FFI_LIBRARY_PATH="$archive_dir" \
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
    --disable-sandbox \
    --quiet \
    --build-system native \
    --package-path "$MAC" \
    --scratch-path "$WORK/swift" \
    --filter PortableReceiverProgressRuntimeTests

printf 'ok: Mac portable receiver progress is value-only, Rust-authoritative and presentation-honest\n'
