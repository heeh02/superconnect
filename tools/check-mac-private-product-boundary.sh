#!/usr/bin/env bash
# Inspect the single native executable. Every build includes both casting roles.
set -euo pipefail

if [[ $# -ne 4 ]]; then
    printf 'usage: %s ROOT SYMBOLS DEMANGLED LINK_MAP\n' "$0" >&2
    exit 64
fi
ROOT="$1"
symbols="$2"
demangled="$3"
link_map="$4"
for evidence in "$symbols" "$demangled" "$link_map"; do
    [[ -f "$evidence" && -s "$evidence" ]] || {
        printf 'mac_product_evidence_missing: %s\n' "$evidence" >&2
        exit 1
    }
done

private_markers=(
    _sc_mac_private_udp_marker
    _sc_mac_private_mirror_primary_marker
    _sc_mac_private_reverse_sink_marker
    _sc_mac_private_responder_session_driver_marker
    _sc_mac_private_responder_capability_driver_marker
    _sc_mac_private_receiver_wire_ingress_marker
    _sc_mac_private_session_control_wire_marker
    _sc_mac_private_responder_owner_transport_adapter_marker
    _sc_mac_private_responder_auth_store_marker
    _sc_mac_private_receiver_media_control_marker
    _sc_mac_private_receiver_dashboard_marker
    _sc_mac_private_receiver_presentation_active_marker_v1
    _sc_mac_private_receiver_app_marker
    _sc_mac_private_view_only_receiver_contract_marker
)
for marker in "${private_markers[@]}"; do
    grep -Fxq "$marker" "$symbols" || {
        printf 'mac_private_marker_missing: %s\n' "$marker" >&2
        exit 1
    }
done

for required in ExistingDisplaySource PrimaryDisplayController PrimaryDisplayTopologyOwner; do
    grep -Fq "$required" "$demangled" || {
        printf 'mac_mirror_primary_symbol_missing: %s\n' "$required" >&2
        exit 1
    }
done

reverse_sink_marker_source="$ROOT/mac/Sources/SuperconnectPrivateReverseSink/CompositionMarker.swift"
for required in MacReceiverTransportRuntime MacPrivateReceiverConnectionRuntime \
    MacPrivateReceiverDependencyFactory MacPrivateReceiverService \
    MacPrivateReceiverPresentationRuntime \
    MacPrivateReceiverNetworkObserver NWPrivateReceiverNetworkPathMonitor \
    MacPrivateReceiverWirelessServiceAdapter \
    MacPrivateReceiverMediaOwnerRuntime MacPrivateReceiverRecoveryCoordinator \
    NWReceiverTransportSocketDriver DispatchReceiverTransportTimerDriver \
    MacPrivateResponderAdmissionDriver MacPrivateResponderSessionCoordinator \
    MacPrivateResponderSessionDriver MacPrivateResponderCapabilityDriver \
    MacPrivateResponderOwnerTransportAdapter MacPrivateResponderAuthCryptography \
    MacPrivateResponderPairSecretCredentialStore MacPrivateResponderSerialWorkScheduler \
    MacPrivateResponderSystemEntropy MacPrivateReceiverMediaControlDriver \
    MacPrivateReceiverPostReadyControlClassifier ReceiverWireIngressDecoder \
    MacPrivateSessionControlWireCodec MacPrivateSessionControlWireDriver \
    VideoDecoder MacReceiverMediaRuntime ReceiverVideoView
do
    grep -Fq "String(reflecting: $required.self)" "$reverse_sink_marker_source" || {
        printf 'mac_reverse_sink_marker_type_missing: %s\n' "$required" >&2
        exit 1
    }
done

if [[ -e "$ROOT/mac/Sources/SuperconnectPrivateReverseSink/ReceiverListener.swift" ]] || \
    grep -Eq '(^|[^[:alnum:]_])ReceiverListener([^[:alnum:]_]|$)' "$demangled"
then
    printf 'mac_legacy_receiver_listener_present\n' >&2
    exit 1
fi

for target in SuperconnectPrivateUdp SuperconnectPrivateMirrorPrimary SuperconnectPrivateReverseSink; do
    grep -Fq "$target" "$link_map" || {
        printf 'mac_target_missing_from_link_map: %s\n' "$target" >&2
        exit 1
    }
done
printf 'ok: one Mac product contains UDP, display topology and authenticated receiver owners\n'
