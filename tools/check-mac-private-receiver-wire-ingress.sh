#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

SOURCE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
sources=(
    "$SOURCE/ReceiverWireIngressModels.swift"
    "$SOURCE/ReceiverWireIngressDecoder.swift"
    "$SOURCE/ReceiverTransportRuntimeWireIngress.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_private_receiver_wire_ingress_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_private_receiver_wire_ingress_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

rg -Fq 'private var decoder: FrameDecoder?' "$SOURCE/ReceiverWireIngressDecoder.swift" || {
    printf 'mac_private_receiver_wire_ingress_rust_frame_decoder_missing\n' >&2
    exit 1
}
for call in 'VideoFrameMeta.hasMagic' 'VideoFrameMeta.parse'; do
    rg -Fq "$call" "$SOURCE/ReceiverWireIngressDecoder.swift" || {
        printf 'mac_private_receiver_wire_ingress_video_meta_abi_missing: %s\n' "$call" >&2
        exit 1
    }
done
if rg -n 'import (AppKit|SwiftUI|Network|Security|CryptoKit)|JSON(Serialization|Decoder)|PortableSession|VideoDecoder|ReceiverWindow|ReceiverVideoView|VTDecompression' \
    "${sources[@]}"; then
    printf 'mac_private_receiver_wire_ingress_scope_escape\n' >&2
    exit 1
fi
rg -Fq 'callbacks.onWireFrame(owner, frame)' \
    "$SOURCE/ReceiverTransportRuntimeWireIngress.swift" || {
    printf 'mac_private_receiver_wire_ingress_owner_tag_missing\n' >&2
    exit 1
}
rg -Fq 'releaseWireIngressOwned(client)' \
    "$SOURCE/ReceiverTransportRuntimeAdmission.swift" || {
    printf 'mac_private_receiver_wire_ingress_release_seam_missing\n' >&2
    exit 1
}
rg -Fq '@_cdecl("sc_mac_private_receiver_wire_ingress_marker")' \
    "$SOURCE/CompositionMarker.swift" || {
    printf 'mac_private_receiver_wire_ingress_paid_marker_missing\n' >&2
    exit 1
}
printf 'ok: Mac paid receiver wire ingress is owner-scoped and transport-only\n'
printf 'ok: FrameDecoder and VideoFrameMeta remain the active Rust wire boundaries\n'

if [[ "$MODE" == "full" ]]; then
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-$ROOT/.build/clang-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-$ROOT/.build/swiftpm-module-cache}"
    export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test --disable-sandbox \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-private-receiver-wire-ingress-active" \
        --filter 'MacReceiverWireIngressTests|MacReceiverTransportRuntimeTests'
    printf 'ok: owner fragmentation/coalescing/poison/meta/isolation tests passed on active Rust\n'
fi
