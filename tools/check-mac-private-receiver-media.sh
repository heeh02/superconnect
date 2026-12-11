#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

PRIVATE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
sources=(
    "$PRIVATE/ReceiverMediaTypes.swift"
    "$PRIVATE/VideoDecoder.swift"
    "$PRIVATE/MacReceiverMediaRuntime.swift"
    "$PRIVATE/ReceiverVideoView.swift"
    "$PRIVATE/MacPrivateReceiverMediaOwnerRuntime.swift"
    "$PRIVATE/MacPrivateReceiverRecoveryCoordinator.swift"
    "$PRIVATE/MacPrivateReceiverService+Recovery.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_private_receiver_media_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_private_receiver_media_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

runtime="$PRIVATE/MacReceiverMediaRuntime.swift"
decoder="$PRIVATE/VideoDecoder.swift"
view="$PRIVATE/ReceiverVideoView.swift"

if rg -n 'import (Network|SwiftUI)|NW(Connection|Listener|Path)|ReceiverConnection|PortableSessionRuntime|RustInitiatorSessionDriver|ReceiverListener' \
    "$runtime" "$decoder" "$view"; then
    printf 'mac_private_receiver_media_transport_or_app_leak\n' >&2
    exit 1
fi
if rg -n 'onSampleBuffer|\.decode\(' "$runtime"; then
    printf 'mac_private_receiver_media_double_decode_path\n' >&2
    exit 1
fi
for fact in receiverComplete decoderSubmit decoderOutput renderCalled observationEnded; do
    grep -Fq ".$fact(" "$runtime" || {
        printf 'mac_private_receiver_media_progress_fact_missing: %s\n' "$fact" >&2
        exit 1
    }
done
grep -Fq 'VideoAccessUnitIdentity' "$decoder" || {
    printf 'mac_private_receiver_media_decoder_identity_missing\n' >&2
    exit 1
}
grep -Fq 'CMSampleBufferCreateReadyWithImageBuffer' "$view" || {
    printf 'mac_private_receiver_media_pixel_render_path_missing\n' >&2
    exit 1
}
if rg -n 'import VideoToolbox|VTDecompression|EncodedVideoAccessUnit' "$view"; then
    printf 'mac_private_receiver_view_decode_capability_present\n' >&2
    exit 1
fi
if rg -n 'MacReceiverMediaRuntime' "$ROOT/mac/Sources/superconnect-app"; then
    printf 'mac_private_receiver_media_premature_gui_integration\n' >&2
    exit 1
fi

grep -Fq 'MacReceiverMediaRuntime.self' "$PRIVATE/CompositionMarker.swift" || {
    printf 'mac_private_receiver_media_vip_marker_missing\n' >&2
    exit 1
}
grep -Fq 'MacPrivateReceiverRecoveryCoordinator.self' "$PRIVATE/CompositionMarker.swift" || {
    printf 'mac_private_receiver_recovery_vip_marker_missing\n' >&2
    exit 1
}
for fact in beginReliableRecovery requestKeyframe handleRecoverableFailure; do
    rg -Fq "$fact" "$PRIVATE/MacPrivateReceiverMediaOwnerRuntime.swift" \
        "$PRIVATE/MacPrivateReceiverService+Recovery.swift" || {
        printf 'mac_private_receiver_recovery_fact_missing: %s\n' "$fact" >&2
        exit 1
    }
done
if rg -n 'recovery_anchor|mediaRecoveryVersion' \
    "$PRIVATE/MacPrivateReceiverRecoveryCoordinator.swift" \
    "$PRIVATE/MacPrivateReceiverService+Recovery.swift"; then
    printf 'mac_private_receiver_reliable_recovery_extension_leak\n' >&2
    exit 1
fi
grep -Fq 'MacReceiverMediaRuntime' "$ROOT/tools/check-mac-private-product-boundary.sh" || {
    printf 'mac_private_receiver_media_product_boundary_gate_missing\n' >&2
    exit 1
}
grep -Fq 'check-mac-private-product-boundary.sh' \
    "$ROOT/tools/check-mac-product-compositions.sh" || {
    printf 'mac_private_product_boundary_not_reached_from_composition_gate\n' >&2
    exit 1
}

printf 'ok: Mac private receiver media has typed identity, single decode and honest progress\n'

if [[ "$MODE" == "full" ]]; then
    export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/sc-clang-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/sc-swiftpm-module-cache}"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
        --disable-sandbox \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-private-receiver-media-gate" \
        --filter 'MacReceiverMediaRuntimeTests|VideoDecoderIdentityTests|MacPrivateReceiverMediaOwnerRuntimeTests|MacPrivateReceiverRecoveryTests'
    printf 'ok: Mac receiver runtime tests; VT round-trips run when available and may explicitly skip unless SC_REQUIRE_VT_ROUNDTRIP=1\n'
fi
