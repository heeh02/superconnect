#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRIVATE="$ROOT/mac/Sources/SuperconnectPrivateReverseSink"
SERVICE="$PRIVATE/MacPrivateReceiverService.swift"
PRESENTATION_SERVICE="$PRIVATE/MacPrivateReceiverService+Presentation.swift"
RUNTIME="$PRIVATE/MacPrivateReceiverPresentationRuntime.swift"
CODEC="$PRIVATE/MacPrivateReceiverPresentationCodec.swift"
VIEW_MODEL="$ROOT/mac/Sources/superconnect-app/ViewModels/MacPrivateReceiverViewModel.swift"

for symbol in sc_receiver_presentation_new_v1 sc_receiver_presentation_apply_v1 \
    sc_receiver_presentation_snapshot_v1 sc_receiver_presentation_free_v1
do
    grep -Fq "$symbol" "$RUNTIME" "$CODEC" || {
        printf 'mac_receiver_presentation_abi_missing: %s\n' "$symbol" >&2
        exit 1
    }
done
grep -Fq '@_cdecl("sc_mac_private_receiver_presentation_active_marker_v1")' "$RUNTIME" || {
    printf 'mac_receiver_presentation_active_marker_missing\n' >&2
    exit 1
}
for fact in '.listener(' '.admissionAccepted(' '.admissionAwaitingApproval(' \
    '.admissionAuthenticated(' '.capabilityCommitted(' '.sessionReady(' \
    '.mediaConfigured(' '.mediaProgress(' '.inputRemote('
do
    grep -Fq "$fact" "$SERVICE" "$PRESENTATION_SERVICE" || {
        printf 'mac_receiver_presentation_service_fact_missing: %s\n' "$fact" >&2
        exit 1
    }
done
if grep -Fq 'record.stage' "$SERVICE" "$PRESENTATION_SERVICE" || \
    grep -Fq 'emptyStage' "$SERVICE" "$PRESENTATION_SERVICE" || \
    grep -Fq 'presentation = .init(' "$VIEW_MODEL"
then
    printf 'mac_receiver_presentation_swift_decision_authority_present\n' >&2
    exit 1
fi
if [[ -e "$PRIVATE/MacPrivateReceiverServicePresentation.swift" ]]; then
    printf 'mac_receiver_presentation_legacy_projection_present\n' >&2
    exit 1
fi
printf 'ok: Mac private receiver presentation is Rust-owned and platform-fact driven\n'

if [[ "${1:-}" == "--structure-only" ]]; then
    exit 0
fi
export SC_MAC_CORE_FFI_LIBRARY_PATH="$("$ROOT/tools/build-mac-core-ffi.sh" --host)"
"$ROOT/tools/with-apple-toolchain.sh" xcrun swift test \
    --package-path "$ROOT/mac" --disable-sandbox \
    --filter 'MacPrivateReceiver(PresentationRuntime|Service|Dashboard|ViewModel)Tests'
