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
    "$PRIVATE/MacPrivateReceiverMediaControlModels.swift"
    "$PRIVATE/MacPrivateReceiverMediaControlCodec.swift"
    "$PRIVATE/MacPrivateReceiverMediaControlDriver.swift"
    "$ROOT/mac/Sources/SuperconnectCore/VideoConfigControl.swift"
    "$ROOT/mac/Sources/SuperconnectCore/CoreWireFFI.swift"
)
for source in "${sources[@]}"; do
    test -f "$source" || {
        printf 'mac_private_receiver_media_control_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_private_receiver_media_control_source_oversized: %s:%s\n' \
            "$source" "$lines" >&2
        exit 1
    fi
done

models="${sources[0]}"
codec="${sources[1]}"
driver="${sources[2]}"
for value in \
    MacPrivateReceiverVideoConfiguration MacPrivateReceiverVideoEpoch \
    MacPrivateReceiverMediaControlEvent MacPrivateReceiverTaggedMediaControlEvent \
    MacPrivateReceiverMediaControlFailure MacPrivateReceiverPostReadyControlClassification
do
    rg -q "public (struct|enum) $value" "$models" || {
        printf 'mac_private_receiver_media_control_value_missing: %s\n' "$value" >&2
        exit 1
    }
done
for contract in \
    'VideoConfigControl(wirePayload: payload)' 'MediaRecoveryControl(wirePayload: payload' \
    'videoEpoch' 'firstFrameSeq'
do
    grep -Fq "$contract" "$codec" || {
        printf 'mac_private_receiver_media_control_contract_missing: %s\n' "$contract" >&2
        exit 1
    }
done
core_wire="${sources[4]}"
for contract in \
    'sc_media_recovery_wire_decode_v1' 'sc_media_recovery_wire_encode_v1' \
    'output.generation' 'output.recovery_id' 'output.source_frame_id'
do
    grep -Fq "$contract" "$core_wire" || {
        printf 'mac_private_receiver_media_control_core_wire_missing: %s\n' "$contract" >&2
        exit 1
    }
done
core_video_config="${sources[3]}"
for contract in \
    '16...8_192' 'refreshRate <= 240' 'sc_video_config_wire_decode_v1' \
    'sc_video_config_wire_encode_v1' 'SC_VIDEO_CODEC_H264_V1' 'SC_VIDEO_HDR_OFF_V1'
do
    grep -Fq "$contract" "$core_video_config" || {
        printf 'mac_private_receiver_media_control_core_contract_missing: %s\n' "$contract" >&2
        exit 1
    }
done
grep -Fq 'public let context: MacPrivateSessionControlWireContext' "$models" || {
    printf 'mac_private_receiver_media_control_context_missing\n' >&2
    exit 1
}
context_source="$PRIVATE/MacPrivateSessionControlWireModels.swift"
for identity in owner wireGeneration sessionGeneration; do
    rg -q "public let $identity:" "$context_source" || {
        printf 'mac_private_receiver_media_control_identity_missing: %s\n' "$identity" >&2
        exit 1
    }
done

forbidden='import (AppKit|SwiftUI|Network|AVFoundation|VideoToolbox)|MacPrivateResponderSessionCoordinator|PortableSessionRuntime|ReceiverVideoView|VideoDecoder|VTDecompression|CMSampleBuffer|submitAccessUnit|pushVideo'
if rg -n "$forbidden" "${sources[@]}"; then
    printf 'mac_private_receiver_media_control_session_media_or_ui_leak\n' >&2
    exit 1
fi
if rg -n 'MacPrivateReceiverMediaControlDriver' "$ROOT/mac/Sources/superconnect-app"; then
    printf 'mac_private_receiver_media_control_premature_gui_integration\n' >&2
    exit 1
fi
grep -Fq 'Result<' "$driver" || {
    printf 'mac_private_receiver_media_control_typed_result_missing\n' >&2
    exit 1
}
grep -Fq 'case other' "$models" || {
    printf 'mac_private_receiver_post_ready_classifier_missing\n' >&2
    exit 1
}
grep -Fq 'sc_mac_private_receiver_media_control_marker' "$PRIVATE/CompositionMarker.swift" || {
    printf 'mac_private_receiver_media_control_marker_missing\n' >&2
    exit 1
}
for proof in MacPrivateReceiverMediaControlDriver \
    _sc_mac_private_receiver_media_control_marker
do
    grep -Fq "$proof" "$ROOT/tools/check-mac-private-product-boundary.sh" || {
        printf 'mac_private_receiver_media_control_product_gate_missing: %s\n' "$proof" >&2
        exit 1
    }
done
for proof in SuperconnectPrivateReverseSink MacPrivateReceiverService; do
    grep -Fq "$proof" "$ROOT/tools/check-mac-product-compositions.sh" || {
        printf 'mac_private_receiver_isolation_gate_missing: %s\n' "$proof" >&2
        exit 1
    }
done

printf 'ok: Mac private post-ready media CONTROL is strict, typed, owner-tagged, and Session-free\n'

if [[ "$MODE" == "full" ]]; then
    export CLANG_MODULE_CACHE_PATH="${CLANG_MODULE_CACHE_PATH:-/tmp/sc-clang-module-cache}"
    export SWIFTPM_MODULECACHE_OVERRIDE="${SWIFTPM_MODULECACHE_OVERRIDE:-/tmp/sc-swiftpm-module-cache}"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
        --disable-sandbox \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-private-receiver-media-control-gate" \
        --filter MacPrivateReceiverMediaControlTests
    printf 'ok: Mac private media CONTROL sender-golden and post-ready isolation traces pass\n'
fi
