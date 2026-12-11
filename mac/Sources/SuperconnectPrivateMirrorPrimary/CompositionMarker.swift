import SuperconnectCore

/// Additional facts supplied only when the real mirror/primary drivers are linked.
public func macPrivateMirrorPrimarySessionCapabilities() -> SessionCapabilityAuthorization {
    [.projectionMirror, .projectionPrimary]
}

/// Standard product capability bound, backed only by drivers linked in this target.
public func macPrivateCapabilityIntentProfile() -> PortableCapabilityIntentProductProfile {
    .init(
        localRoles: [.source],
        sourceTopologies: [.extend, .mirror, .primary],
        sinkPresentations: [.windowed],
        inputPolicies: [.viewOnly, .remoteControl],
        transportPreferences: [.reliable, .lowestLatency],
        topologies: [.direct]
    )
}

/// Release proof for the real mirror-source and primary-topology implementation target.
@_cdecl("sc_mac_private_mirror_primary_marker")
@inline(never)
public func macPrivateMirrorPrimaryCompositionMarker() -> UInt32 {
    let mirrorType = String(reflecting: ExistingDisplaySource.self)
    let primaryType = String(reflecting: PrimaryDisplayController.self)
    return UInt32(truncatingIfNeeded: mirrorType.utf8.count &* 31 &+ primaryType.utf8.count)
}
