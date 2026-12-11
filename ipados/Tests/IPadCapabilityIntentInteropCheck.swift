import Foundation

private enum IntentInteropError: Error {
    case failed(String)
}

private final class IntentWriter: @unchecked Sendable {
    struct Pending {
        let bytes: Data
        let completion: @Sendable (Bool) -> Void
    }

    private(set) var pending = [Pending]()

    func send(_ bytes: Data, completion: @escaping @Sendable (Bool) -> Void) {
        pending.append(.init(bytes: bytes, completion: completion))
    }

    func complete(_ index: Int = 0, success: Bool = true) throws {
        guard pending.indices.contains(index) else {
            throw IntentInteropError.failed("intent writer completion missing")
        }
        let value = pending.remove(at: index)
        value.completion(success)
    }
}

/// Test-only foreign peer that still calls the canonical C reducer and both Rust-owned codecs.
private final class RawIntentPeer: @unchecked Sendable {
    private let handle: OpaquePointer
    private let generation: UInt64

    init(
        generation: UInt64,
        side: UInt8,
        localRole: UInt8,
        desiredPeerRole: UInt8,
        sourceTopology: UInt8,
        productCapabilities: UInt64,
        peerCapabilities: UInt64
    ) throws {
        var config = ScCapabilityIntentConfigV2()
        config.struct_size = UInt32(MemoryLayout<ScCapabilityIntentConfigV2>.size)
        config.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        config.generation = generation
        config.product_capabilities = productCapabilities
        config.peer_capabilities = peerCapabilities
        config.side = side
        config.desired_peer_role = desiredPeerRole
        config.local_role = localRole
        config.source_topology = sourceTopology
        config.sink_presentation = UInt8(SC_COLLABORATION_INTENT_SINK_WINDOWED)
        config.input_policy = UInt8(SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY)
        config.transport_preference = UInt8(SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE)
        config.topology = UInt8(SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT)
        var created: OpaquePointer?
        let status = sc_capability_intent_negotiation_new_v2(&config, &created)
        guard status == SC_OK, let created else {
            throw IntentInteropError.failed(
                "foreign intent reducer creation failed status=\(status) product=\(productCapabilities) peer=\(peerCapabilities) side=\(side) local=\(localRole) desired=\(desiredPeerRole) source=\(sourceTopology)"
            )
        }
        handle = created
        self.generation = generation
    }

    deinit {
        precondition(sc_capability_intent_negotiation_free_v2(handle) == SC_OK)
    }

    func apply(_ event: ScCapabilityIntentEventV2) throws -> [ScCapabilityIntentEffectV2] {
        var event = event
        var effects = Array(
            repeating: ScCapabilityIntentEffectV2(),
            count: Int(SC_CAPABILITY_INTENT_MAX_EFFECTS_V2))
        var count = 0
        let status = effects.withUnsafeMutableBufferPointer {
            sc_capability_intent_negotiation_apply_v2(
                handle, &event, $0.baseAddress, $0.count, &count)
        }
        guard status == SC_OK, count <= effects.count else {
            throw IntentInteropError.failed("foreign intent reducer apply failed")
        }
        return Array(effects.prefix(count))
    }

    func peerHello() -> ScCapabilityIntentEventV2 {
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        event.generation = generation
        event.negotiation_version = 2
        event.has_negotiation_version = 1
        event.event_type = UInt8(SC_CAPABILITY_INTENT_EVENT_PEER_HELLO)
        return event
    }

    static func profileBytes(
        generation: UInt64, role: UInt8, capabilities: UInt64
    ) throws -> Data {
        var profile = ScCapabilityIntentProfileV2()
        profile.struct_size = UInt32(MemoryLayout<ScCapabilityIntentProfileV2>.size)
        profile.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        profile.generation = generation
        profile.capabilities = capabilities
        profile.sender_role = role
        var needed = 0
        let query = sc_capability_intent_profile_wire_encode_v2(&profile, nil, 0, &needed)
        guard query == SC_BUFFER_TOO_SMALL, needed > 0 else {
            throw IntentInteropError.failed("foreign profile sizing failed")
        }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes {
            sc_capability_intent_profile_wire_encode_v2(
                &profile, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &needed)
        }
        guard status == SC_OK else { throw IntentInteropError.failed("foreign profile encoding failed") }
        return output
    }

    static func decodeProfile(_ bytes: Data) throws -> ScCapabilityIntentProfileV2 {
        var profile = ScCapabilityIntentProfileV2()
        profile.struct_size = UInt32(MemoryLayout<ScCapabilityIntentProfileV2>.size)
        profile.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        let status = bytes.withUnsafeBytes {
            sc_capability_intent_profile_wire_decode_v2(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &profile)
        }
        guard status == SC_OK else { throw IntentInteropError.failed("foreign profile decode failed") }
        return profile
    }

    static func encode(_ event: ScCapabilityIntentEventV2) throws -> Data {
        var event = event
        var needed = 0
        let query = sc_capability_intent_wire_encode_v2(&event, nil, 0, &needed)
        guard query == SC_BUFFER_TOO_SMALL, needed > 0 else {
            throw IntentInteropError.failed("foreign intent sizing failed")
        }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes {
            sc_capability_intent_wire_encode_v2(
                &event, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &needed)
        }
        guard status == SC_OK else { throw IntentInteropError.failed("foreign intent encoding failed") }
        return output
    }

    static func decode(_ bytes: Data) throws -> ScCapabilityIntentEventV2 {
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        let status = bytes.withUnsafeBytes {
            sc_capability_intent_wire_decode_v2(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &event)
        }
        guard status == SC_OK else { throw IntentInteropError.failed("foreign intent decode failed") }
        return event
    }

    static func event(from effect: ScCapabilityIntentEffectV2) -> ScCapabilityIntentEventV2 {
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        event.generation = effect.generation
        event.negotiation_version = effect.negotiation_version
        event.has_negotiation_version = 1
        event.event_type = effect.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER)
            ? UInt8(SC_CAPABILITY_INTENT_EVENT_OFFER)
            : effect.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION)
                ? UInt8(SC_CAPABILITY_INTENT_EVENT_SELECTION)
                : UInt8(SC_CAPABILITY_INTENT_EVENT_COMMIT)
        event.offerer_role = effect.offerer_role
        event.selector_role = effect.selector_role
        event.projection = effect.projection
        event.transport = effect.transport
        event.local_role = effect.resolved_local_role
        event.source_topology = effect.resolved_source_topology
        event.sink_presentation = effect.resolved_sink_presentation
        event.input_policy = effect.resolved_input_policy
        event.transport_preference = effect.resolved_transport_preference
        event.topology = effect.resolved_topology
        return event
    }

    static func outbound(_ effects: [ScCapabilityIntentEffectV2]) throws -> Data {
        guard let effect = effects.first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER)
                || $0.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION)
                || $0.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT)
        }) else { throw IntentInteropError.failed("foreign outbound intent missing") }
        return try encode(event(from: effect))
    }

    static func profileCapabilities(role: UInt8, sourceTopologies: [UInt8]) -> UInt64 {
        var value = bit(UInt8(SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE), role)
        for topology in sourceTopologies {
            value |= bit(UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY), topology)
        }
        value |= bit(UInt8(SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION),
                    UInt8(SC_COLLABORATION_INTENT_SINK_WINDOWED))
        value |= bit(UInt8(SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY),
                    UInt8(SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY))
        value |= bit(UInt8(SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE),
                    UInt8(SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE))
        value |= bit(UInt8(SC_COLLABORATION_INTENT_AXIS_TOPOLOGY),
                    UInt8(SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT))
        return value
    }

    private static func bit(_ axis: UInt8, _ value: UInt8) -> UInt64 {
        sc_ipados_collaboration_intent_bit_v1(axis, value)
    }
}

@main
enum IPadCapabilityIntentInteropCheck {
    static func main() throws {
        try IPadCoreABI.validate()
        try checkMacExtendToIPadSelector()
        try checkIPadMirrorToMacSelector()
        try checkSelectorRejectsUnadvertisedTopology()
        print("ipados_capability_intent_interop_ok")
    }

    private static func checkMacExtendToIPadSelector() throws {
        let generation: UInt64 = 711
        let selectorWriter = IntentWriter()
        var completed: Bool?
        let selector = IPadCanonicalCapabilityIntent(
            send: { bytes, completion in selectorWriter.send(bytes, completion: completion) },
            complete: { completed = $0 },
            mode: .selectorResponder)
        try selector.start(generation: generation)

        let selectorProfile = RawIntentPeer.profileCapabilities(
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            sourceTopologies: [
                UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_PRIMARY),
            ])
        let sourceProfile = RawIntentPeer.profileCapabilities(
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            sourceTopologies: [UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND)])
        let source = try RawIntentPeer(
            generation: generation,
            side: UInt8(SC_CAPABILITY_INTENT_SIDE_OFFERER),
            localRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            desiredPeerRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            sourceTopology: UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
            productCapabilities: sourceProfile,
            peerCapabilities: selectorProfile)
        try selector.receiveProfile(RawIntentPeer.profileBytes(
            generation: generation,
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            capabilities: sourceProfile))
        let localProfile = try RawIntentPeer.decodeProfile(selectorWriter.pending[0].bytes)
        try require(localProfile.sender_role == UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
                    "iPad selector profile role was not sink")
        for topology in [SC_COLLABORATION_INTENT_SOURCE_EXTEND,
                         SC_COLLABORATION_INTENT_SOURCE_MIRROR,
                         SC_COLLABORATION_INTENT_SOURCE_PRIMARY] {
            let bit = sc_ipados_collaboration_intent_bit_v1(
                UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY), UInt8(topology))
            try require(localProfile.capabilities & bit != 0,
                        "iPad selector profile omitted source topology")
        }
        let offer = try RawIntentPeer.outbound(try source.apply(source.peerHello()))
        let offerEvent = try RawIntentPeer.decode(offer)
        try require(offerEvent.event_type == UInt8(SC_CAPABILITY_INTENT_EVENT_OFFER)
                    && offerEvent.source_topology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                    "Mac-like offer was not canonical Extend")
        try selector.receive(offer)
        let selection = try RawIntentPeer.decode(selectorWriter.pending[1].bytes)
        try require(selection.event_type == UInt8(SC_CAPABILITY_INTENT_EVENT_SELECTION)
                    && selection.source_topology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                    "iPad selector did not select the offered Extend topology")
        let commit = try RawIntentPeer.outbound(try source.apply(selection))
        try selector.receive(commit)
        let snapshot = try selector.snapshot()
        try require(snapshot.resolvedSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND)
                    && snapshot.bindingSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                    "iPad selector did not resolve/bind Extend")
        try require(completed == nil, "selector completed before profile/selection writes")
        try selectorWriter.complete(0)
        try selectorWriter.complete(0)
        try require(completed == true, "selector completion barrier did not open")
    }

    private static func checkIPadMirrorToMacSelector() throws {
        let generation: UInt64 = 811
        let sourceWriter = IntentWriter()
        var completed: Bool?
        let source = IPadCanonicalCapabilityIntent(
            send: { bytes, completion in sourceWriter.send(bytes, completion: completion) },
            complete: { completed = $0 },
            mode: .sourceOfferer)
        try source.start(generation: generation)
        let sourceProfile = try RawIntentPeer.decodeProfile(sourceWriter.pending[0].bytes)
        let selectorProfile = RawIntentPeer.profileCapabilities(
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            sourceTopologies: [
                UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_PRIMARY),
            ])
        let selector = try RawIntentPeer(
            generation: generation,
            side: UInt8(SC_CAPABILITY_INTENT_SIDE_SELECTOR),
            localRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            desiredPeerRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            sourceTopology: UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
            productCapabilities: selectorProfile,
            peerCapabilities: sourceProfile.capabilities)
        _ = try selector.apply(selector.peerHello())
        let selectorProfileBytes = try RawIntentPeer.profileBytes(
            generation: generation,
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            capabilities: selectorProfile)
        try source.receiveProfile(selectorProfileBytes)
        let offer = sourceWriter.pending[1].bytes
        let offerEvent = try RawIntentPeer.decode(offer)
        try require(offerEvent.source_topology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
                    "iPad source did not offer fixed Mirror")
        let selection = try RawIntentPeer.outbound(try selector.apply(offerEvent))
        try source.receive(selection)
        let sourceSnapshot = try source.snapshot()
        try require(sourceSnapshot.resolvedSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR)
                    && sourceSnapshot.bindingSourceTopology
                    == UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
                    "iPad source did not resolve/bind Mirror")
        let commit = sourceWriter.pending[2].bytes
        _ = try selector.apply(try RawIntentPeer.decode(commit))
        try require(completed == nil, "iPad source completed before profile/offer/commit writes")
        try sourceWriter.complete(0)
        try sourceWriter.complete(0)
        try sourceWriter.complete(0)
        try require(completed == true, "iPad source writer completion barrier did not open")
    }

    private static func checkSelectorRejectsUnadvertisedTopology() throws {
        let generation: UInt64 = 911
        let selectorWriter = IntentWriter()
        let selector = IPadCanonicalCapabilityIntent(
            send: { bytes, completion in selectorWriter.send(bytes, completion: completion) },
            complete: { _ in },
            mode: .selectorResponder)
        try selector.start(generation: generation)
        let selectorProfile = RawIntentPeer.profileCapabilities(
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            sourceTopologies: [
                UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_PRIMARY),
            ])
        let sourceProfile = RawIntentPeer.profileCapabilities(
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            sourceTopologies: [UInt8(SC_COLLABORATION_INTENT_SOURCE_APPLICATION)])
        let source = try RawIntentPeer(
            generation: generation,
            side: UInt8(SC_CAPABILITY_INTENT_SIDE_OFFERER),
            localRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            desiredPeerRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK),
            sourceTopology: UInt8(SC_COLLABORATION_INTENT_SOURCE_APPLICATION),
            productCapabilities: sourceProfile,
            peerCapabilities: selectorProfile | sc_ipados_collaboration_intent_bit_v1(
                UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY),
                UInt8(SC_COLLABORATION_INTENT_SOURCE_APPLICATION)))
        try selector.receiveProfile(RawIntentPeer.profileBytes(
            generation: generation,
            role: UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE),
            capabilities: sourceProfile))
        let offer = try RawIntentPeer.outbound(try source.apply(source.peerHello()))
        do {
            try selector.receive(offer)
            throw IntentInteropError.failed("selector accepted unadvertised Application topology")
        } catch IPadCapabilityIntentError.invalidValue {
            return
        }
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw IntentInteropError.failed(message) }
    }
}
