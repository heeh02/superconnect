import Foundation

public enum IPadCapabilityError: Error, Equatable {
    case invalidValue
    case coreFailure(Int32)
    case rejected(UInt8)
}

/// Canonical Rust legacy-v1 fallback for peers that do not advertise capability-intent-v2.
/// Production Source and Receiver paths prefer IPadCanonicalCapabilityIntent v2.
public final class IPadCanonicalCapability: @unchecked Sendable {
    public enum Mode: Sendable { case selectorReceiver, sourceOfferer }

    private let lock = NSRecursiveLock()
    private let mode: Mode
    private let side: UInt8
    private let localRole: UInt8
    private let desiredPeerRole: UInt8
    private let projection: UInt8
    private let transport: UInt8
    private let authorizedCapabilities: UInt64
    private var handle: OpaquePointer?
    private var generation: UInt64 = 0
    private var committed = false
    private var connected = false
    private var pendingWrites = 0
    private var completed = false
    private var failed = false
    private var closed = false
    private let send: (Data, @escaping @Sendable (Bool) -> Void) throws -> Void
    private let complete: (Bool) -> Void

    public convenience init(
        send: @escaping (Data, @escaping @Sendable (Bool) -> Void) throws -> Void,
        complete: @escaping (Bool) -> Void
    ) {
        self.init(send: send, complete: complete, mode: .selectorReceiver)
    }

    public init(
        send: @escaping (Data, @escaping @Sendable (Bool) -> Void) throws -> Void,
        complete: @escaping (Bool) -> Void,
        mode: Mode
    ) {
        self.send = send; self.complete = complete; self.mode = mode
        switch mode {
        case .selectorReceiver:
            side = UInt8(SC_CAPABILITY_SIDE_SELECTOR)
            localRole = UInt8(SC_CAPABILITY_ROLE_RECEIVER)
            desiredPeerRole = UInt8(SC_CAPABILITY_ROLE_HOST)
        case .sourceOfferer:
            side = UInt8(SC_CAPABILITY_SIDE_OFFERER)
            localRole = UInt8(SC_CAPABILITY_ROLE_HOST)
            desiredPeerRole = UInt8(SC_CAPABILITY_ROLE_RECEIVER)
        }
        projection = UInt8(SC_CAPABILITY_PROJECTION_EXTEND)
        transport = UInt8(SC_CAPABILITY_TRANSPORT_TCP)
        authorizedCapabilities = Self.capabilities(for: localRole)
    }

    deinit { close() }

    public func start(generation: UInt64) throws {
        lock.lock(); defer { lock.unlock() }
        guard mode == .sourceOfferer, handle == nil, generation != 0, !closed else {
            throw IPadCapabilityError.invalidValue
        }
        try create(generation: generation)
        var hello = ScCapabilityEventV1()
        hello.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        hello.api_version = UInt32(SC_API_VERSION_V1)
        hello.generation = generation
        hello.negotiation_version = 1
        hello.event_type = UInt8(SC_CAPABILITY_EVENT_PEER_HELLO)
        hello.has_negotiation_version = 1
        try apply(hello)
    }

    public func receive(_ payload: Data) throws {
        lock.lock(); defer { lock.unlock() }
        guard !closed, !failed else { throw IPadCapabilityError.invalidValue }
        var event = ScCapabilityEventV1()
        event.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        let decode = payload.withUnsafeBytes {
            sc_capability_wire_decode_v1(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &event)
        }
        guard decode == SC_OK else { throw IPadCapabilityError.coreFailure(decode) }
        if handle == nil {
            guard mode == .selectorReceiver,
                  event.event_type == UInt8(SC_CAPABILITY_EVENT_OFFER), event.generation != 0 else {
                throw IPadCapabilityError.invalidValue
            }
            try create(generation: event.generation)
            var hello = ScCapabilityEventV1()
            hello.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
            hello.api_version = UInt32(SC_API_VERSION_V1)
            hello.generation = event.generation
            hello.negotiation_version = 1
            hello.event_type = UInt8(SC_CAPABILITY_EVENT_PEER_HELLO)
            hello.has_negotiation_version = 1
            try apply(hello)
        }
        guard event.generation == generation else { throw IPadCapabilityError.invalidValue }
        try apply(event)
    }

    public func close() {
        lock.lock(); defer { lock.unlock() }
        guard !closed else { return }
        closed = true; pendingWrites = 0
        if let handle {
            precondition(sc_capability_negotiation_free_v1(handle) == SC_OK)
            self.handle = nil
        }
    }

    private func create(generation: UInt64) throws {
        var config = ScCapabilityConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScCapabilityConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.generation = generation
        config.authorized_capabilities = authorizedCapabilities
        config.side = side; config.local_role = localRole
        config.desired_peer_role = desiredPeerRole
        config.projection = projection; config.transport = transport
        var created: OpaquePointer?
        let status = sc_capability_negotiation_new_v1(&config, &created)
        guard status == SC_OK, let created else { throw IPadCapabilityError.coreFailure(status) }
        self.generation = generation
        handle = created
    }

    private func apply(_ event: ScCapabilityEventV1) throws {
        guard let handle else { throw IPadCapabilityError.invalidValue }
        var event = event
        var effects = Array(repeating: ScCapabilityEffectV1(),
                            count: Int(SC_CAPABILITY_MAX_EFFECTS_V1))
        var count = 0
        let status = effects.withUnsafeMutableBufferPointer {
            sc_capability_negotiation_apply_v1(handle, &event, $0.baseAddress, $0.count, &count)
        }
        guard status == SC_OK, count <= effects.count else {
            throw IPadCapabilityError.coreFailure(status)
        }
        for effect in effects.prefix(count) {
            guard effect.struct_size == UInt32(MemoryLayout<ScCapabilityEffectV1>.size),
                  effect.api_version == UInt32(SC_API_VERSION_V1),
                  effect.generation == generation, effect.reserved == 0 else {
                throw IPadCapabilityError.invalidValue
            }
            switch Int(effect.effect_type) {
            case SC_CAPABILITY_EFFECT_SEND_OFFER,
                 SC_CAPABILITY_EFFECT_SEND_SELECTION,
                 SC_CAPABILITY_EFFECT_SEND_COMMIT:
                pendingWrites += 1
                do {
                    try send(Self.encode(Self.wireEvent(effect))) { [weak self] success in
                        self?.writeCompleted(success)
                    }
                } catch {
                    pendingWrites -= 1
                    throw error
                }
            case SC_CAPABILITY_EFFECT_COMMITTED:
                guard effect.local_role == localRole, effect.peer_role == desiredPeerRole,
                      effect.projection == projection, effect.transport == transport,
                      effect.negotiated == 1 else { throw IPadCapabilityError.invalidValue }
                committed = true
            case SC_CAPABILITY_EFFECT_CONNECTED:
                guard committed, effect.local_role == localRole,
                      effect.peer_role == desiredPeerRole, effect.negotiated == 1 else {
                    throw IPadCapabilityError.invalidValue
                }
                connected = true; finishIfReady()
            case SC_CAPABILITY_EFFECT_REJECTED, SC_CAPABILITY_EFFECT_FATAL:
                finish(false); throw IPadCapabilityError.rejected(effect.reason)
            default: throw IPadCapabilityError.invalidValue
            }
        }
    }

    private func writeCompleted(_ success: Bool) {
        lock.lock(); defer { lock.unlock() }
        guard !closed, pendingWrites > 0 else { return }
        pendingWrites -= 1
        if !success { finish(false); return }
        finishIfReady()
    }

    private func finishIfReady() {
        guard committed, connected, pendingWrites == 0 else { return }
        finish(true)
    }

    private func finish(_ success: Bool) {
        guard !completed else { return }
        completed = true; failed = !success
        complete(success)
    }

    private static func encode(_ value: ScCapabilityEventV1) throws -> Data {
        var value = value, needed = 0
        guard sc_capability_wire_encode_v1(&value, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { throw IPadCapabilityError.invalidValue }
        var output = Data(count: needed), written = needed
        let status = output.withUnsafeMutableBytes {
            sc_capability_wire_encode_v1(&value, $0.bindMemory(to: UInt8.self).baseAddress,
                                         $0.count, &written)
        }
        guard status == SC_OK, written == needed else { throw IPadCapabilityError.coreFailure(status) }
        return output
    }

    private static func wireEvent(_ effect: ScCapabilityEffectV1) -> ScCapabilityEventV1 {
        var output = ScCapabilityEventV1()
        output.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        output.generation = effect.generation
        output.capabilities = effect.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_OFFER)
            ? effect.capabilities : 0
        output.negotiation_version = effect.negotiation_version
        output.event_type = effect.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_OFFER)
            ? UInt8(SC_CAPABILITY_EVENT_OFFER)
            : effect.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_SELECTION)
                ? UInt8(SC_CAPABILITY_EVENT_SELECTION) : UInt8(SC_CAPABILITY_EVENT_COMMIT)
        output.has_negotiation_version = 1
        output.offerer_role = effect.offerer_role; output.selector_role = effect.selector_role
        output.projection = effect.projection; output.transport = effect.transport
        return output
    }

    private static func capabilities(for localRole: UInt8) -> UInt64 {
        let role = localRole == UInt8(SC_CAPABILITY_ROLE_HOST)
            ? SC_CAPABILITY_ID_MEDIA_HOST : SC_CAPABILITY_ID_MEDIA_RECEIVER
        return (UInt64(1) << UInt64(role))
            | (UInt64(1) << UInt64(SC_CAPABILITY_ID_PROJECTION_EXTEND))
            | (UInt64(1) << UInt64(SC_CAPABILITY_ID_TRANSPORT_TCP))
    }
}
