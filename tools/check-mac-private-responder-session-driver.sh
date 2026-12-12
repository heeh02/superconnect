#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

source_root="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
sources=(
    "$source_root/MacPrivateResponderSessionContracts.swift"
    "$source_root/MacPrivateResponderSessionDriver.swift"
    "$source_root/MacPrivateResponderSessionEffectDispatch.swift"
    "$source_root/MacPrivateResponderSessionAuthenticationEffects.swift"
    "$source_root/MacPrivateResponderSessionPlatformEffects.swift"
)
for source in "${sources[@]}"; do
    [[ -f "$source" ]] || {
        printf 'mac_private_responder_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_private_responder_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

forbidden='ReceiverListener|VideoDecoder|ReceiverVideoView|ReceiverWindowController|import (AppKit|SwiftUI|Network|AVFoundation|VideoToolbox)|NW(Connection|Listener)|NSWindow|CMSampleBuffer'
if rg -n "$forbidden" "${sources[@]}"; then
    printf 'mac_private_responder_connected_to_listener_media_or_ui\n' >&2
    exit 1
fi

driver="$source_root/MacPrivateResponderSessionDriver.swift"
dispatch="$source_root/MacPrivateResponderSessionEffectDispatch.swift"
rg -Fq 'runtime = try PortableSecureConnectionRuntime(configuration: configuration)' "$driver" || {
    printf 'mac_private_responder_portable_runtime_missing\n' >&2
    exit 1
}
rg -q 'configuration.side == \.responder' "$driver" || {
    printf 'mac_private_responder_side_guard_missing\n' >&2
    exit 1
}
for effect in \
    openTransport armHandshakeTimer cancelHandshakeTimer loadCredential \
    requestEnrollmentApproval prepareEnrollment generateChallenge sendHelloAck \
    sendEnrollment verifyPeerProof claimAdmission createMutualProof submitFinalAuthAck \
    submitFinalHelloAck writeCredential cancelCredentialWrite commitCapabilities \
    notifyReady notifyStreaming closeTransport notifyClosed releaseAdmission notifyFatal
do
    rg -q "\\.${effect}([,:]|$)" "$dispatch" || {
        printf 'mac_private_responder_effect_missing: %s\n' "$effect" >&2
        exit 1
    }
done
rg -q 'sc_mac_private_responder_session_driver_marker' \
    "$source_root/CompositionMarker.swift" || {
    printf 'mac_private_responder_private_marker_missing\n' >&2
    exit 1
}
printf 'ok: Mac private responder driver remains effect-only and private-target isolated\n'

if [[ "$MODE" == "full" ]]; then
    export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
    "$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
        --disable-sandbox \
        --package-path "$ROOT/mac" \
        --scratch-path "$ROOT/.build/mac-private-responder-session" \
        --filter MacPrivateResponderSessionDriverTests
    printf 'ok: Mac private responder driver active traces pass\n'
fi
