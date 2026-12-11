import SuperconnectBaselineEntitlement
import SuperconnectCore
import SuperconnectMacPlatform
import SuperconnectPrivateMirrorPrimary
import SuperconnectPrivateReverseSink
import SuperconnectPrivateUdp
import SuperconnectProducer

public func macStandardSessionCapabilities() -> SessionCapabilityAuthorization {
    [
        .mediaHost,
        .mediaReceiver,
        .projectionExtend,
        .projectionMirror,
        .projectionPrimary,
        .transportTCP,
    ]
}

public func macStandardCapabilityIntentProfile() -> PortableCapabilityIntentProductProfile {
    .init(
        localRoles: [.source, .sink],
        sourceTopologies: [.extend, .mirror, .primary],
        sinkPresentations: [.windowed],
        inputPolicies: [.viewOnly, .remoteControl],
        transportPreferences: [.reliable, .lowestLatency],
        topologies: [.direct]
    )
}

@_cdecl("sc_mac_standard_composition_v1")
@inline(never)
public func macStandardCompositionMarker() -> UInt32 {
    let header = FrameCodec.encodeHeader(channel: Channel.control.rawValue, flags: 0, payloadLength: 0)
    let seed = macStandardEntitlementCompositionMarker()
        ^ macBaselineExtendDisplayCompositionMarker()
        ^ macPairingPlatformCompositionMarker()
        ^ macPrivateMirrorPrimaryCompositionMarker()
        ^ macPrivateReverseSinkCompositionMarker()
        ^ macPrivateUDPCompositionMarker()
    return header.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
}
