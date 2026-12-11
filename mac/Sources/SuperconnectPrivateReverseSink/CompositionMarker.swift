/// Release proof tied to the Rust-driven receiver transport, decoder, and AppKit receiver surface.
@_cdecl("sc_mac_private_reverse_sink_marker")
@inline(never)
public func macPrivateReverseSinkCompositionMarker() -> UInt32 {
    let presentationABI = macPrivateReceiverPresentationActiveMarkerV1()
    guard presentationABI != 0 else { return 0 }
    let types = [
        String(reflecting: MacReceiverTransportRuntime.self),
        String(reflecting: MacPrivateReceiverConnectionRuntime.self),
        String(reflecting: MacPrivateReceiverDependencyFactory.self),
        String(reflecting: MacPrivateReceiverService.self),
        String(reflecting: MacPrivateReceiverPresentationRuntime.self),
        String(reflecting: MacPrivateReceiverNetworkObserver.self),
        String(reflecting: NWPrivateReceiverNetworkPathMonitor.self),
        String(reflecting: MacPrivateReceiverWirelessServiceAdapter.self),
        String(reflecting: MacPrivateReceiverMediaOwnerRuntime.self),
        String(reflecting: MacPrivateReceiverRecoveryCoordinator.self),
        String(reflecting: NWReceiverTransportSocketDriver.self),
        String(reflecting: DispatchReceiverTransportTimerDriver.self),
        String(reflecting: MacPrivateResponderAdmissionDriver.self),
        String(reflecting: MacPrivateResponderSessionCoordinator.self),
        String(reflecting: MacPrivateResponderSessionDriver.self),
        String(reflecting: ReceiverWireIngressDecoder.self),
        String(reflecting: MacPrivateSessionControlWireDriver.self),
        String(reflecting: MacPrivateResponderCapabilityDriver.self),
        String(reflecting: MacPrivateResponderAuthCryptography.self),
        String(reflecting: MacPrivateResponderPairSecretCredentialStore.self),
        String(reflecting: MacPrivateResponderSerialWorkScheduler.self),
        String(reflecting: MacPrivateResponderSystemEntropy.self),
        String(reflecting: MacPrivateReceiverMediaControlDriver.self),
        String(reflecting: MacPrivateReceiverPostReadyControlClassifier.self),
        String(reflecting: VideoDecoder.self),
        String(reflecting: MacReceiverMediaRuntime.self),
        String(reflecting: ReceiverVideoView.self),
    ]
    let seed = macPrivateResponderAuthStoreCompositionMarker()
        ^ macPrivateReceiverWireIngressMarker()
        ^ macPrivateSessionControlWireMarker()
        ^ macPrivateResponderOwnerTransportAdapterMarker()
        ^ macPrivateResponderCapabilityDriverCompositionMarker()
        ^ macPrivateReceiverMediaControlMarker()
        ^ macPrivateReceiverDashboardCompositionMarker()
        ^ macPrivateViewOnlyReceiverContractMarker()
        ^ presentationABI
    return types.reduce(seed) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Physical Standard all-device proof for the fixed mirror/windowed/view-only/reliable/direct contract.
@_cdecl("sc_mac_private_view_only_receiver_contract_marker")
@inline(never)
public func macPrivateViewOnlyReceiverContractMarker() -> UInt32 {
    0x564f_4e4c
}

/// Separate cross-module proof that the Standard executable selected and invoked its receiver
/// App composition. Keeping the marker in this library prevents whole-module optimization in the
/// executable from erasing the exported C symbol used by the final-artifact gate.
@_cdecl("sc_mac_private_receiver_app_marker")
@inline(never)
public func macPrivateReceiverAppCompositionMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateReceiverService.self),
        String(reflecting: MacPrivateReceiverNetworkObserver.self),
        String(reflecting: MacPrivateReceiverWirelessServiceAdapter.self),
    ].reduce(0x5243_4150) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Test proof for concrete responder authentication and secure-store adapters.
@_cdecl("sc_mac_private_responder_auth_store_marker")
@inline(never)
public func macPrivateResponderAuthStoreCompositionMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateResponderAuthCryptography.self),
        String(reflecting: MacPrivateResponderPairSecretCredentialStore.self),
    ].reduce(macPrivateResponderSessionDriverCompositionMarker()) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Physical product proof for the paid, post-ready typed media CONTROL seam.
@_cdecl("sc_mac_private_receiver_media_control_marker")
@inline(never)
public func macPrivateReceiverMediaControlMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateReceiverMediaControlCodec.self),
        String(reflecting: MacPrivateReceiverMediaControlDriver.self),
        String(reflecting: MacPrivateReceiverPostReadyControlClassifier.self),
    ].reduce(0x4d43_5452) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Unstrippable proof for the private typed responder capability effect driver.
@_cdecl("sc_mac_private_responder_capability_driver_marker")
@inline(never)
public func macPrivateResponderCapabilityDriverCompositionMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateResponderCapabilityDriver.self),
        String(reflecting: MacPrivateResponderSessionCoordinator.self),
        String(reflecting: MacPrivateResponderOwnerTransportAdapter.self),
        String(reflecting: MacPrivateSessionControlWireCodec.self),
    ].reduce(0x4341_5044) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Unstrippable proof for the responder Session effect executor linked by the Standard product.
@_cdecl("sc_mac_private_responder_session_driver_marker")
@inline(never)
public func macPrivateResponderSessionDriverCompositionMarker() -> UInt32 {
    String(reflecting: MacPrivateResponderSessionDriver.self).utf8.reduce(0x5253_4452) {
        ($0 &* 16_777_619) ^ UInt32($1)
    }
}

/// Physical product proof for the paid owner-scoped Rust wire ingress.
@_cdecl("sc_mac_private_receiver_wire_ingress_marker")
@inline(never)
public func macPrivateReceiverWireIngressMarker() -> UInt32 {
    String(reflecting: ReceiverWireIngressDecoder.self).utf8.reduce(0x5749_5245) {
        ($0 &* 16_777_619) ^ UInt32($1)
    }
}

/// Physical product proof for the paid typed responder Session control codec/driver seam.
@_cdecl("sc_mac_private_session_control_wire_marker")
@inline(never)
public func macPrivateSessionControlWireMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateSessionControlWireCodec.self),
        String(reflecting: MacPrivateSessionControlWireDriver.self),
        String(reflecting: MacPrivateResponderSessionOutboundControl.self),
    ].reduce(0x5343_5749) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}

/// Physical product proof for the owner-scoped responder CONTROL transport adapter.
@_cdecl("sc_mac_private_responder_owner_transport_adapter_marker")
@inline(never)
public func macPrivateResponderOwnerTransportAdapterMarker() -> UInt32 {
    String(reflecting: MacPrivateResponderOwnerTransportAdapter.self).utf8
        .reduce(0x4f54_4144) { ($0 &* 16_777_619) ^ UInt32($1) }
}
