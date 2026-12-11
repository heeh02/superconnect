#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 7 ]]; then
    printf 'usage: %s ROOT FREE_SYMBOLS VIP_SYMBOLS FREE_DEMANGLED VIP_DEMANGLED FREE_LINK_MAP VIP_LINK_MAP\n' "$0" >&2
    exit 64
fi

ROOT="$1"
free_symbols="$2"
vip_symbols="$3"
free_demangled="$4"
vip_demangled="$5"
free_link_map="$6"
vip_link_map="$7"

receiver_app_environment="$ROOT/mac/Sources/superconnect-app/App/AppEnvironment.swift"
receiver_view_model="$ROOT/mac/Sources/superconnect-app/ViewModels/MacPrivateReceiverViewModel.swift"

grep -Fq 'authorization: .vip' "$receiver_app_environment" || {
    printf 'vip_receiver_product_authorization_missing\n' >&2
    exit 1
}
if grep -Fq 'MacPrivateReceiverProductAuthorization.make(from:' "$receiver_app_environment" || \
    grep -Fq 'import SuperconnectBaselineEntitlement' "$receiver_view_model"
then
    printf 'vip_receiver_role_depends_on_optional_entitlement\n' >&2
    exit 1
fi

for evidence in "$free_symbols" "$vip_symbols" "$free_demangled" "$vip_demangled" \
    "$free_link_map" "$vip_link_map"
do
    [[ -f "$evidence" ]] || {
        printf 'mac_private_product_evidence_missing: %s\n' "$evidence" >&2
        exit 1
    }
done

private_markers=(
    _sc_mac_private_udp_marker
    _sc_mac_private_device_local_entitlement_marker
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
    if grep -Fxq "$marker" "$free_symbols"; then
        printf 'free_private_marker_present: %s\n' "$marker" >&2
        exit 1
    fi
    grep -Fxq "$marker" "$vip_symbols" || {
        printf 'vip_private_marker_missing: %s\n' "$marker" >&2
        exit 1
    }
done

grep -Fq 'DeviceLocalEntitlementProvider' "$vip_demangled" || {
    printf 'vip_device_local_entitlement_provider_symbol_missing\n' >&2
    exit 1
}
for required in ExistingDisplaySource PrimaryDisplayController PrimaryDisplayTopologyOwner; do
    grep -Fq "$required" "$vip_demangled" || {
        printf 'vip_mirror_primary_symbol_missing: %s\n' "$required" >&2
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
        printf 'vip_reverse_sink_marker_type_missing: %s\n' "$required" >&2
        exit 1
    }
done

if [[ -e "$ROOT/mac/Sources/SuperconnectPrivateReverseSink/ReceiverListener.swift" ]] || \
    grep -Eq '(^|[^[:alnum:]_])ReceiverListener([^[:alnum:]_]|$)' "$vip_demangled"
then
    printf 'vip_legacy_receiver_listener_present\n' >&2
    exit 1
fi

receiver_app_marker_source="$ROOT/mac/Sources/SuperconnectPrivateReverseSink/CompositionMarker.swift"
for required in MacPrivateReceiverService MacPrivateReceiverPresentationRuntime \
    MacPrivateReceiverNetworkObserver \
    MacPrivateReceiverWirelessServiceAdapter
do
    grep -Fq "String(reflecting: $required.self)" "$receiver_app_marker_source" || {
        printf 'vip_receiver_app_marker_type_missing: %s\n' "$required" >&2
        exit 1
    }
done

for target in SuperconnectPrivateUdp SuperconnectPrivateEntitlement \
    SuperconnectPrivateMirrorPrimary SuperconnectPrivateReverseSink
do
    if grep -Fq "$target" "$free_link_map"; then
        printf 'free_private_target_present_in_link_map: %s\n' "$target" >&2
        exit 1
    fi
    grep -Fq "$target" "$vip_link_map" || {
        printf 'vip_private_target_missing_from_link_map: %s\n' "$target" >&2
        exit 1
    }
done

for forbidden in UdpVideoSender UdpVideoPacket UdpVideoReceiver UdpVideoReassembler \
    DeviceLocalEntitlementProvider ExistingDisplaySource PrimaryDisplayController \
    PrimaryDisplayTopologyOwner PrimaryRestore \
    makePrimary restorePrimary ConsumerCodec MacReceiverTransportRuntime \
    MacPrivateReceiverConnectionRuntime MacPrivateReceiverDependencyFactory \
    MacPrivateReceiverService MacPrivateReceiverPresentationRuntime \
    MacPrivateReceiverNetworkObserver NWPrivateReceiverNetworkPathMonitor \
    MacPrivateReceiverWirelessServiceAdapter \
    MacPrivateReceiverMediaOwnerRuntime MacPrivateReceiverRecoveryCoordinator \
    NWReceiverTransportSocketDriver \
    DispatchReceiverTransportTimerDriver ReceiverWireIngressDecoder \
    MacPrivateSessionControlWireCodec MacPrivateSessionControlWireDriver \
    MacPrivateResponderOwnerTransportAdapter ReceiverListener VideoDecoder \
    MacReceiverMediaRuntime MacPrivateReceiverDashboardView ReceiverVideoView \
    MacPrivateResponderAdmissionDriver \
    MacPrivateResponderSessionCoordinator MacPrivateResponderSessionDriver \
    MacPrivateResponderCapabilityDriver MacPrivateResponderAuthCryptography \
    MacPrivateResponderPairSecretCredentialStore MacPrivateResponderSerialWorkScheduler \
    MacPrivateResponderSystemEntropy MacPrivateReceiverMediaControlDriver \
    MacPrivateReceiverPostReadyControlClassifier \
    MacPrivateReceiverComposition MacPrivateReceiverViewModel \
    MacPrivateReceiverWorkspace
do
    if grep -Fq "$forbidden" "$free_demangled"; then
        printf 'free_forbidden_symbol_present: %s\n' "$forbidden" >&2
        exit 1
    fi
done

printf 'ok: final Free GUI release executable excludes private UDP, entitlement, and mirror/primary symbols\n'
printf 'ok: VIP retains private responder Session, auth, capability, media CONTROL, and dashboard drivers\n'
printf 'ok: all declared Mac paid platform implementations are physically split\n'
