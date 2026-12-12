#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
MODE="${1:-full}"
if [[ "$MODE" != "full" && "$MODE" != "--structure-only" ]]; then
    printf 'usage: %s [--structure-only]\n' "$0" >&2
    exit 64
fi

sources=(
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionIdentifiers.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionModels.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionFFICodec.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionEventEncoder.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionEffectDecoder.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionSnapshotDecoder.swift"
    "$ROOT/mac/Sources/SuperconnectCore/PortableSessionRuntime.swift"
)
for source in "${sources[@]}"; do
    [[ -f "$source" ]] || {
        printf 'mac_portable_session_source_missing: %s\n' "$source" >&2
        exit 1
    }
    lines="$(wc -l < "$source" | tr -d '[:space:]')"
    if (( lines > 500 )); then
        printf 'mac_portable_session_source_oversized: %s:%s\n' "$source" "$lines" >&2
        exit 1
    fi
done

forbidden='import (AppKit|SwiftUI|Network|Combine|Security)|NW(Connection|Endpoint|Listener|Path)|URLSession|UserDefaults|Keychain|JSON|Crypto|CredentialStore|DispatchQueue|OperationQueue|(^|[^A-Za-z])async([^A-Za-z]|$)|(^|[^A-Za-z])await([^A-Za-z]|$)'
if rg -n "$forbidden" "${sources[@]}"; then
    printf 'mac_portable_session_platform_or_effect_executor_dependency_present\n' >&2
    exit 1
fi

models="$ROOT/mac/Sources/SuperconnectCore/PortableSessionModels.swift"
encoder="$ROOT/mac/Sources/SuperconnectCore/PortableSessionEventEncoder.swift"
decoder="$ROOT/mac/Sources/SuperconnectCore/PortableSessionEffectDecoder.swift"
runtime="$ROOT/mac/Sources/SuperconnectCore/PortableSessionRuntime.swift"
for declaration in \
    PortableSessionConfiguration PortableSessionEvent PortableSessionEffect \
    PortableSessionSnapshot PortableSessionRuntime
do
    rg -q "public (struct|enum|final class) $declaration" "${sources[@]}" || {
        printf 'mac_portable_session_public_declaration_missing: %s\n' "$declaration" >&2
        exit 1
    }
done

for event in \
    START TRANSPORT_OPENED PEER_HELLO_ACK PEER_HELLO CREDENTIAL_LOADED \
    ENROLLMENT_OPENED ENROLLMENT_APPROVED ENROLLMENT_PREPARED CHALLENGE_GENERATED \
    AUTH_PROOF_CREATED PEER_AUTH PEER_PROOF_VERIFIED ADMISSION_CLAIM_SUCCEEDED \
    ADMISSION_CLAIM_FAILED MUTUAL_PROOF_CREATED PEER_AUTH_ACK MUTUAL_PROOF_VERIFIED \
    CREDENTIAL_WRITE_COMPLETED FINAL_ACK_SUBMITTED CAPABILITIES_COMMITTED \
    STREAMING_STARTED CLOSE_REQUESTED TRANSPORT_CLOSED TRANSPORT_FAILED TIMER_FIRED
do
    rg -q "SC_SESSION_EVENT_${event}" "$encoder" || {
        printf 'mac_portable_session_event_missing: %s\n' "$event" >&2
        exit 1
    }
done

for effect in \
    openTransport armHandshakeTimer cancelHandshakeTimer sendHello loadCredential \
    openEnrollment requestEnrollmentApproval prepareEnrollment generateChallenge \
    sendHelloAck sendEnrollment createAuthProof verifyPeerProof claimAdmission \
    createMutualProof submitFinalAuthAck submitFinalHelloAck sendAuth verifyMutualProof \
    writeCredential cancelCredentialWrite commitCapabilities notifyReady notifyStreaming \
    closeTransport notifyClosed releaseAdmission notifyFatal
do
    rg -q "\\.${effect}([,:]|$)" "$decoder" || {
        printf 'mac_portable_session_effect_missing: %s\n' "$effect" >&2
        exit 1
    }
done
if rg -n 'SC_SESSION_SIDE_INITIATOR|SC_SESSION_SIDE_RESPONDER' "$runtime"; then
    printf 'mac_portable_session_runtime_hardcoded_side_present\n' >&2
    exit 1
fi
reverse_sink="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
responder_driver="$reverse_sink/MacPrivateResponderSessionDriver.swift"
if rg -n 'PortableSessionRuntime' "$reverse_sink"; then
    printf 'mac_responder_independent_session_runtime_present\n' >&2
    exit 1
fi
reverse_session_users="$(rg -l 'PortableSecureConnectionRuntime' "$reverse_sink" || true)"
if [[ "$reverse_session_users" != "$responder_driver" ]]; then
    printf 'mac_portable_session_reverse_sink_owner_invalid\n' >&2
    printf '%s\n' "$reverse_session_users" >&2
    exit 1
fi
rg -q 'let runtime: PortableSecureConnectionRuntime' "$responder_driver" || {
    printf 'mac_portable_session_responder_owner_missing\n' >&2
    exit 1
}
printf 'ok: Mac portable session models cover both sides without platform effects\n'

if [[ "$MODE" == "full" ]]; then
    env -u SC_MAC_GUI_COMPOSITION bash "$ROOT/mac/test-core-active.sh" \
        --scratch-path "$ROOT/.build/mac-portable-session" \
        --filter 'PortableSessionRuntimeTests|RustInitiatorSessionDriverTests'
    printf 'ok: every Mac graph requires the canonical Rust session archive for both sides\n'
fi
