import Foundation

public enum IPadCapabilityIntentError: Error, Equatable {
    case invalidValue
    case coreFailure(Int32)
    case rejected(UInt8)
}

public struct IPadCapabilityIntentSnapshot: Equatable, Sendable {
    public let generation: UInt64
    public let resolvedSourceTopology: UInt8
    public let bindingSourceTopology: UInt8?
    public let bindingNegotiated: Bool
}

/// Single-owner adapter for the canonical capability-intent-v2 reducer and its C-owned codecs.
/// The product source uses the fixed mirror profile; the selector chooses only from Core-validated
/// profile intersections after it receives an offer.
public final class IPadCanonicalCapabilityIntent: @unchecked Sendable {
    public enum Mode: Sendable { case sourceOfferer, selectorResponder }

    private let lock = NSRecursiveLock()
    private let mode: Mode
    private let localRole: UInt8
    private let desiredPeerRole: UInt8
    private let side: UInt8
    private let localCapabilities: UInt64
    private var sourceTopology: UInt8 = UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR)
    private var sinkPresentation: UInt8 = UInt8(SC_COLLABORATION_INTENT_SINK_WINDOWED)
    private var inputPolicy: UInt8 = UInt8(SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY)
    private var transportPreference: UInt8 = UInt8(SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE)
    private var topology: UInt8 = UInt8(SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT)
    private let send: (Data, @escaping @Sendable (Bool) -> Void) throws -> Void
    private let complete: (Bool) -> Void
    private var handle: OpaquePointer?
    private var generation: UInt64 = 0
    private var peerCapabilities: UInt64 = 0
    private var peerProfileReceived = false
    private var pendingWrites = 0
    private var committed = false
    private var connected = false
    private var completed = false
    private var closed = false

    public init(
        send: @escaping (Data, @escaping @Sendable (Bool) -> Void) throws -> Void,
        complete: @escaping (Bool) -> Void,
        mode: Mode
    ) {
        self.send = send; self.complete = complete; self.mode = mode
        switch mode {
        case .sourceOfferer:
            localRole = UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE)
            desiredPeerRole = UInt8(SC_COLLABORATION_INTENT_ROLE_SINK)
            side = UInt8(SC_CAPABILITY_INTENT_SIDE_OFFERER)
        case .selectorResponder:
            localRole = UInt8(SC_COLLABORATION_INTENT_ROLE_SINK)
            desiredPeerRole = UInt8(SC_COLLABORATION_INTENT_ROLE_SOURCE)
            side = UInt8(SC_CAPABILITY_INTENT_SIDE_SELECTOR)
        }
        localCapabilities = mode == .selectorResponder
            ? Self.selectorProfileCapabilities()
            : Self.fixedProfileCapabilities(localRole: localRole)
    }

    deinit { close() }

    public func start(generation: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        guard handle == nil, !closed, generation != 0 else {
            throw IPadCapabilityIntentError.invalidValue
        }
        self.generation = mode == .selectorResponder ? 0 : generation
        if mode == .sourceOfferer { try sendProfile() }
    }

    public func receiveProfile(_ payload: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed, !peerProfileReceived else {
            throw IPadCapabilityIntentError.invalidValue
        }
        var profile = ScCapabilityIntentProfileV2()
        profile.struct_size = UInt32(MemoryLayout<ScCapabilityIntentProfileV2>.size)
        profile.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        let status = payload.withUnsafeBytes {
            sc_capability_intent_profile_wire_decode_v2(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &profile)
        }
        guard status == SC_OK else { throw IPadCapabilityIntentError.coreFailure(status) }
        guard profile.generation != 0, profile.sender_role == desiredPeerRole,
              profile.capabilities != 0 else {
            throw IPadCapabilityIntentError.invalidValue
        }
        if mode == .selectorResponder && generation == 0 {
            generation = profile.generation
            try sendProfile()
        } else {
            guard profile.generation == generation else {
                throw IPadCapabilityIntentError.invalidValue
            }
        }
        peerProfileReceived = true; peerCapabilities = profile.capabilities
        if mode == .sourceOfferer {
            try createReducer(); try apply(peerHello())
        }
    }

    public func receive(_ payload: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed, peerProfileReceived else {
            throw IPadCapabilityIntentError.invalidValue
        }
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        let status = payload.withUnsafeBytes {
            sc_capability_intent_wire_decode_v2(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &event)
        }
        guard status == SC_OK else { throw IPadCapabilityIntentError.coreFailure(status) }
        guard event.generation == generation, event.has_negotiation_version == 1,
              event.negotiation_version == 2 else {
            throw IPadCapabilityIntentError.invalidValue
        }
        if handle == nil {
            guard mode == .selectorResponder,
                  event.event_type == UInt8(SC_CAPABILITY_INTENT_EVENT_OFFER) else {
                throw IPadCapabilityIntentError.invalidValue
            }
            try configureSelector(for: event); try apply(peerHello())
        } else {
            let expected = mode == .sourceOfferer
                ? UInt8(SC_CAPABILITY_INTENT_EVENT_SELECTION)
                : UInt8(SC_CAPABILITY_INTENT_EVENT_COMMIT)
            guard event.event_type == expected else {
                throw IPadCapabilityIntentError.invalidValue
            }
        }
        try apply(event)
    }

    public func snapshot() throws -> IPadCapabilityIntentSnapshot {
        lock.lock(); defer { lock.unlock() }
        guard let handle else { throw IPadCapabilityIntentError.invalidValue }
        var value = ScCapabilityIntentSnapshotV2()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityIntentSnapshotV2>.size)
        value.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        let status = sc_capability_intent_negotiation_snapshot_v2(handle, &value)
        guard status == SC_OK, value.generation == generation else {
            throw IPadCapabilityIntentError.coreFailure(status)
        }
        return .init(
            generation: value.generation,
            resolvedSourceTopology: value.resolved_source_topology,
            bindingSourceTopology: value.has_binding == 1 ? value.binding_source_topology : nil,
            bindingNegotiated: value.binding_negotiated == 1
        )
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true; pendingWrites = 0
        if let handle {
            precondition(sc_capability_intent_negotiation_free_v2(handle) == SC_OK)
            self.handle = nil
        }
    }

    private func sendProfile() throws {
        var profile = ScCapabilityIntentProfileV2()
        profile.struct_size = UInt32(MemoryLayout<ScCapabilityIntentProfileV2>.size)
        profile.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        profile.generation = generation; profile.capabilities = localCapabilities
        profile.sender_role = localRole
        let payload = try Self.encodeProfile(profile)
        pendingWrites += 1
        do { try send(payload) { [weak self] in self?.writeCompleted($0) } }
        catch { pendingWrites -= 1; throw error }
    }

    private func createReducer() throws {
        var config = ScCapabilityIntentConfigV2()
        config.struct_size = UInt32(MemoryLayout<ScCapabilityIntentConfigV2>.size)
        config.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        config.generation = generation; config.product_capabilities = localCapabilities
        config.peer_capabilities = peerCapabilities; config.side = side
        config.desired_peer_role = desiredPeerRole; config.local_role = localRole
        config.source_topology = sourceTopology; config.sink_presentation = sinkPresentation
        config.input_policy = inputPolicy; config.transport_preference = transportPreference
        config.topology = topology
        var created: OpaquePointer?
        let status = sc_capability_intent_negotiation_new_v2(&config, &created)
        guard status == SC_OK, let created else {
            throw IPadCapabilityIntentError.coreFailure(status)
        }
        handle = created
    }

    private func configureSelector(for event: ScCapabilityIntentEventV2) throws {
        guard event.offerer_role == desiredPeerRole, event.selector_role == localRole,
              event.local_role == desiredPeerRole, event.projection == event.source_topology,
              event.transport == event.transport_preference else {
            throw IPadCapabilityIntentError.invalidValue
        }
        let axes: [(UInt8, UInt8)] = [
            (UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY), event.source_topology),
            (UInt8(SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION), event.sink_presentation),
            (UInt8(SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY), event.input_policy),
            (UInt8(SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE), event.transport_preference),
            (UInt8(SC_COLLABORATION_INTENT_AXIS_TOPOLOGY), event.topology),
        ]
        let localRoleBit = Self.coreBit(
            UInt8(SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE), localRole)
        let peerRoleBit = Self.coreBit(
            UInt8(SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE), desiredPeerRole)
        guard localRoleBit != 0, peerRoleBit != 0,
              localCapabilities & localRoleBit != 0, peerCapabilities & peerRoleBit != 0 else {
            throw IPadCapabilityIntentError.invalidValue
        }
        for (axis, value) in axes {
            let bit = Self.coreBit(axis, value)
            guard bit != 0, localCapabilities & bit != 0, peerCapabilities & bit != 0 else {
                throw IPadCapabilityIntentError.invalidValue
            }
        }
        sourceTopology = event.source_topology; sinkPresentation = event.sink_presentation
        inputPolicy = event.input_policy; transportPreference = event.transport_preference
        topology = event.topology
        try createReducer()
    }

    private func apply(_ event: ScCapabilityIntentEventV2) throws {
        guard let handle else { throw IPadCapabilityIntentError.invalidValue }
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
            throw IPadCapabilityIntentError.coreFailure(status)
        }
        for effect in effects.prefix(count) {
            guard effect.struct_size == UInt32(MemoryLayout<ScCapabilityIntentEffectV2>.size),
                  effect.api_version == UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2),
                  effect.generation == generation, effect.reserved0 == 0,
                  effect.reserved1 == 0, effect.reserved2 == 0 else {
                throw IPadCapabilityIntentError.invalidValue
            }
            switch Int(effect.effect_type) {
            case SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER,
                 SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION,
                 SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT:
                pendingWrites += 1
                do {
                    try send(Self.encodeEvent(Self.event(from: effect))) { [weak self] in
                        self?.writeCompleted($0)
                    }
                } catch { pendingWrites -= 1; throw error }
            case SC_CAPABILITY_INTENT_EFFECT_COMMITTED:
                try validateBinding(effect); committed = true
            case SC_CAPABILITY_INTENT_EFFECT_CONNECTED:
                try validateBinding(effect); connected = true; finishIfReady()
            case SC_CAPABILITY_INTENT_EFFECT_REJECTED,
                 SC_CAPABILITY_INTENT_EFFECT_FATAL:
                finish(false); throw IPadCapabilityIntentError.rejected(effect.reason)
            default: throw IPadCapabilityIntentError.invalidValue
            }
        }
    }

    private func validateBinding(_ effect: ScCapabilityIntentEffectV2) throws {
        guard effect.local_role == localRole, effect.peer_role == desiredPeerRole,
              effect.negotiated == 1, effect.resolved_local_role == localRole,
              effect.resolved_source_topology == sourceTopology,
              effect.resolved_sink_presentation == sinkPresentation,
              effect.resolved_input_policy == inputPolicy,
              effect.resolved_transport_preference == transportPreference,
              effect.resolved_topology == topology else {
            throw IPadCapabilityIntentError.invalidValue
        }
    }

    private func writeCompleted(_ success: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !closed, pendingWrites > 0 else { return }
        pendingWrites -= 1
        if success { finishIfReady() } else { finish(false) }
    }

    private func finishIfReady() {
        guard committed, connected, pendingWrites == 0 else { return }
        finish(true)
    }

    private func finish(_ success: Bool) {
        guard !completed else { return }
        completed = true; complete(success)
    }

    private func peerHello() -> ScCapabilityIntentEventV2 {
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        event.generation = generation; event.negotiation_version = 2
        event.has_negotiation_version = 1
        event.event_type = UInt8(SC_CAPABILITY_INTENT_EVENT_PEER_HELLO)
        return event
    }

    private static func event(from effect: ScCapabilityIntentEffectV2) -> ScCapabilityIntentEventV2 {
        var event = ScCapabilityIntentEventV2()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEventV2>.size)
        event.api_version = UInt32(SC_CAPABILITY_INTENT_API_VERSION_V2)
        event.generation = effect.generation; event.negotiation_version = effect.negotiation_version
        event.has_negotiation_version = 1
        event.event_type = effect.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER)
            ? UInt8(SC_CAPABILITY_INTENT_EVENT_OFFER)
            : effect.effect_type == UInt8(SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION)
                ? UInt8(SC_CAPABILITY_INTENT_EVENT_SELECTION)
                : UInt8(SC_CAPABILITY_INTENT_EVENT_COMMIT)
        event.offerer_role = effect.offerer_role; event.selector_role = effect.selector_role
        event.projection = effect.projection; event.transport = effect.transport
        event.local_role = effect.resolved_local_role
        event.source_topology = effect.resolved_source_topology
        event.sink_presentation = effect.resolved_sink_presentation
        event.input_policy = effect.resolved_input_policy
        event.transport_preference = effect.resolved_transport_preference
        event.topology = effect.resolved_topology
        return event
    }

    private static func encodeEvent(_ event: ScCapabilityIntentEventV2) throws -> Data {
        var event = event, needed = 0
        let query = sc_capability_intent_wire_encode_v2(&event, nil, 0, &needed)
        guard query == SC_BUFFER_TOO_SMALL, needed > 0, needed <= 1_024 else {
            throw IPadCapabilityIntentError.coreFailure(query)
        }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes {
            sc_capability_intent_wire_encode_v2(
                &event, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &needed)
        }
        guard status == SC_OK, needed == output.count else {
            throw IPadCapabilityIntentError.coreFailure(status)
        }
        return output
    }

    private static func encodeProfile(_ profile: ScCapabilityIntentProfileV2) throws -> Data {
        var profile = profile, needed = 0
        let query = sc_capability_intent_profile_wire_encode_v2(&profile, nil, 0, &needed)
        guard query == SC_BUFFER_TOO_SMALL, needed > 0, needed <= 768 else {
            throw IPadCapabilityIntentError.coreFailure(query)
        }
        var output = Data(count: needed)
        let status = output.withUnsafeMutableBytes {
            sc_capability_intent_profile_wire_encode_v2(
                &profile, $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &needed)
        }
        guard status == SC_OK, needed == output.count else {
            throw IPadCapabilityIntentError.coreFailure(status)
        }
        return output
    }

    private static func coreBit(_ axis: UInt8, _ value: UInt8) -> UInt64 {
        sc_ipados_collaboration_intent_bit_v1(axis, value)
    }

    private static func fixedProfileCapabilities(localRole: UInt8) -> UInt64 {
        coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_LOCAL_ROLE), localRole)
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY),
                      UInt8(SC_COLLABORATION_INTENT_SOURCE_MIRROR))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_SINK_PRESENTATION),
                      UInt8(SC_COLLABORATION_INTENT_SINK_WINDOWED))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_INPUT_POLICY),
                      UInt8(SC_COLLABORATION_INTENT_INPUT_VIEW_ONLY))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_TRANSPORT_PREFERENCE),
                      UInt8(SC_COLLABORATION_INTENT_TRANSPORT_RELIABLE))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_TOPOLOGY),
                      UInt8(SC_COLLABORATION_INTENT_TOPOLOGY_DIRECT))
    }

    private static func selectorProfileCapabilities() -> UInt64 {
        fixedProfileCapabilities(localRole: UInt8(SC_COLLABORATION_INTENT_ROLE_SINK))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY),
                      UInt8(SC_COLLABORATION_INTENT_SOURCE_EXTEND))
            | coreBit(UInt8(SC_COLLABORATION_INTENT_AXIS_SOURCE_TOPOLOGY),
                      UInt8(SC_COLLABORATION_INTENT_SOURCE_PRIMARY))
    }
}
