import Foundation

public enum IPadSessionError: Error, Equatable {
    case invalidConfiguration
    case malformedCoreOutput
    case coreFailure(Int32)
}

public struct IPadSessionEffect: Sendable {
    public let type: UInt32
    public let operation: UInt64
    public let timerToken: UInt64
    public let admissionClaim: UInt64
    public let credential: UInt64
    public let challenge: UInt64
    public let proof: UInt64
    public let envelope: UInt64
    public let localEnrollmentKey: UInt64
    public let peerEnrollmentKey: UInt64
    public let authVersion: UInt16
    public let mediaRole: UInt8
    public let enrollment: Bool
    public let identity: String?
    public let fatalReason: UInt32

    init(_ value: ScSessionEffectV1, generation: UInt64) throws {
        guard value.struct_size == UInt32(MemoryLayout<ScSessionEffectV1>.size),
              value.api_version == UInt32(SC_API_VERSION_V1),
              value.reserved0 == 0, value.reserved1 == 0, value.reserved2 == 0,
              value.enrollment <= 1,
              value.presence & IPadCanonicalSession.Field.generation == 0
                || value.generation == generation else {
            throw IPadSessionError.malformedCoreOutput
        }
        type = value.type; operation = value.operation; timerToken = value.timer_token
        admissionClaim = value.admission_claim; credential = value.credential
        challenge = value.challenge; proof = value.proof; envelope = value.envelope
        localEnrollmentKey = value.local_enrollment_key
        peerEnrollmentKey = value.peer_enrollment_key
        authVersion = value.auth_version; mediaRole = value.media_role
        enrollment = value.enrollment == 1; fatalReason = value.fatal_reason
        if value.presence & IPadCanonicalSession.Field.identity != 0 {
            let length = Int(value.identity.length)
            let bytes = withUnsafeBytes(of: value.identity.bytes) { Array($0) }
            guard length > 0, length <= 128, bytes[length...].allSatisfy({ $0 == 0 }),
                  let decoded = String(bytes: bytes[..<length], encoding: .utf8) else {
                throw IPadSessionError.malformedCoreOutput
            }
            identity = decoded
        } else {
            guard value.identity.length == 0 else { throw IPadSessionError.malformedCoreOutput }
            identity = nil
        }
    }
}

/// Serial, copied-value binding for the canonical Rust responder session reducer.
public final class IPadCanonicalSession {
    public enum Field {
        public static let generation: UInt64 = 1 << 0
        public static let operation: UInt64 = 1 << 1
        public static let timer: UInt64 = 1 << 2
        public static let admissionClaim: UInt64 = 1 << 3
        public static let credential: UInt64 = 1 << 4
        public static let candidateCredential: UInt64 = 1 << 5
        public static let challenge: UInt64 = 1 << 6
        public static let localChallenge: UInt64 = 1 << 7
        public static let peerChallenge: UInt64 = 1 << 8
        public static let proof: UInt64 = 1 << 9
        public static let envelope: UInt64 = 1 << 10
        public static let localEnrollmentKey: UInt64 = 1 << 11
        public static let peerEnrollmentKey: UInt64 = 1 << 12
        public static let identity: UInt64 = 1 << 13
        public static let authVersion: UInt64 = 1 << 14
    }

    public let generation: UInt64
    public let localIdentity: String
    private var handle: OpaquePointer?

    public init(generation: UInt64, localIdentity: String) throws {
        let identity = Data(localIdentity.utf8)
        guard generation != 0, !identity.isEmpty, identity.count <= 128 else {
            throw IPadSessionError.invalidConfiguration
        }
        self.generation = generation; self.localIdentity = localIdentity
        var config = ScSessionConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScSessionConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.generation = generation
        config.first_operation_id = 2
        config.local_enrollment_key = 1
        config.side = UInt32(SC_SESSION_SIDE_RESPONDER)
        config.media_role = UInt32(SC_SESSION_MEDIA_ROLE_RECEIVER)
        config.origin = UInt32(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED)
        config.local_identity = Self.identity(identity)
        var created: OpaquePointer?
        let status = sc_session_new_v1(&config, &created)
        guard status == SC_OK, let created else { throw IPadSessionError.coreFailure(status) }
        handle = created
    }

    deinit { if let handle { precondition(sc_session_free_v1(handle) == SC_OK) } }

    public func apply(
        type: UInt32, configure: (inout ScSessionEventV1) -> Void = { _ in }
    ) throws -> [IPadSessionEffect] {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var event = ScSessionEventV1()
        event.struct_size = UInt32(MemoryLayout<ScSessionEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = type
        event.presence = Field.generation
        event.generation = generation
        configure(&event)
        var effects = Array(repeating: ScSessionEffectV1(),
                            count: Int(SC_SESSION_MAX_EFFECTS_V1))
        var written: UInt32 = 0, needed: UInt32 = 0
        let status = effects.withUnsafeMutableBufferPointer {
            sc_session_apply_v1(handle, &event, $0.baseAddress, UInt32($0.count),
                                &written, &needed)
        }
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        guard needed == UInt32(SC_SESSION_MAX_EFFECTS_V1), written <= needed else {
            throw IPadSessionError.malformedCoreOutput
        }
        return try effects.prefix(Int(written)).map { try IPadSessionEffect($0, generation: generation) }
    }

    public func phase() throws -> UInt32 {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var value = ScSessionSnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScSessionSnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_session_snapshot_v1(handle, &value)
        guard status == SC_OK, value.generation == generation,
              value.invariants_hold == 1 else { throw IPadSessionError.coreFailure(status) }
        return value.phase
    }

    public static func setOperation(_ operation: UInt64, in event: inout ScSessionEventV1) {
        precondition(operation != 0)
        event.presence |= Field.operation; event.operation = operation
    }

    public static func setIdentity(_ identity: String, in event: inout ScSessionEventV1) {
        let bytes = Data(identity.utf8)
        precondition(!bytes.isEmpty && bytes.count <= 128)
        event.presence |= Field.identity
        event.peer_identity = Self.identity(bytes)
    }

    public static func setArtifact(
        _ value: UInt64, field: UInt64, in event: inout ScSessionEventV1
    ) {
        precondition(value != 0); event.presence |= field
        switch field {
        case Field.credential: event.credential = value
        case Field.candidateCredential: event.candidate_credential = value
        case Field.challenge: event.challenge = value
        case Field.localChallenge: event.local_challenge = value
        case Field.peerChallenge: event.peer_challenge = value
        case Field.proof: event.proof = value
        case Field.envelope: event.envelope = value
        case Field.peerEnrollmentKey: event.peer_enrollment_key = value
        case Field.admissionClaim: event.admission_claim = value
        default: preconditionFailure("unsupported session artifact field")
        }
    }

    private static func identity(_ bytes: Data) -> ScSessionPeerIdentityV1 {
        var value = ScSessionPeerIdentityV1(); value.length = UInt32(bytes.count)
        withUnsafeMutableBytes(of: &value.bytes) { $0.copyBytes(from: bytes) }
        return value
    }
}

public struct IPadSecureControlEnvelope: Sendable {
    public let kind: UInt32
    public let detail: UInt32
}

public struct IPadSecureInboundFrame: Sendable {
    public let channel: UInt8
    public let flags: UInt8
    public var payload: Data
    public let control: IPadSecureControlEnvelope?
}
enum IPadStagedIngressError: Error, Equatable {
    case emptyInput, invalidState, staleCompletion, identityExhausted
}

struct IPadStagedIngressCompletion: Hashable, Sendable {
    let generation: UInt64, operation: UInt64, identifier: UInt64
}

/// Serial platform owner for Core's one-frame staged ingress contract.
final class IPadStagedIngress {
    typealias Push = (Data?) throws -> IPadSecureInboundFrame?
    typealias Route = (inout IPadSecureInboundFrame) throws -> Void
    private enum Phase: Equatable {
        case idle, draining(UInt64), routing(UInt64), waiting(UInt64), terminal
    }

    let generation: UInt64
    private var phase = Phase.idle
    private var nextOperation: UInt64 = 1
    private var nextCompletion: UInt64 = 1
    private var pending = Set<UInt64>()

    init(generation: UInt64) {
        precondition(generation != 0)
        self.generation = generation
    }

    var isTerminal: Bool { phase == .terminal }
    var acceptsInput: Bool { phase == .idle }

    func begin(_ bytes: Data, push: Push, route: Route) throws {
        guard !bytes.isEmpty else { poison(); throw IPadStagedIngressError.emptyInput }
        guard case .idle = phase else { poison(); throw IPadStagedIngressError.invalidState }
        guard nextOperation != UInt64.max else {
            poison(); throw IPadStagedIngressError.identityExhausted
        }
        let operation = nextOperation
        nextOperation += 1
        phase = .draining(operation)
        do { try drain(bytes, operation: operation, push: push, route: route) }
        catch { poison(); throw error }
    }

    func holdCompletion() throws -> IPadStagedIngressCompletion? {
        let operation: UInt64
        switch phase {
        case .routing(let value), .waiting(let value): operation = value
        case .terminal: throw IPadStagedIngressError.invalidState
        default: return nil
        }
        guard nextCompletion != UInt64.max else {
            poison(); throw IPadStagedIngressError.identityExhausted
        }
        let identifier = nextCompletion
        nextCompletion += 1
        pending.insert(identifier)
        return .init(generation: generation, operation: operation, identifier: identifier)
    }

    func complete(
        _ completion: IPadStagedIngressCompletion, push: Push, route: Route
    ) throws {
        let operation: UInt64
        switch phase {
        case .routing(let value), .waiting(let value): operation = value
        default: poison(); throw IPadStagedIngressError.staleCompletion
        }
        guard completion.generation == generation, completion.operation == operation,
              pending.remove(completion.identifier) != nil else {
            poison(); throw IPadStagedIngressError.staleCompletion
        }
        guard pending.isEmpty, phase == .waiting(operation) else { return }
        phase = .draining(operation)
        do { try drain(nil, operation: operation, push: push, route: route) }
        catch { poison(); throw error }
    }

    func cancel() { poison() }

    private func drain(
        _ first: Data?, operation: UInt64, push: Push, route: Route
    ) throws {
        var input = first
        while true {
            guard phase == .draining(operation) else {
                throw IPadStagedIngressError.invalidState
            }
            guard var frame = try push(input) else { phase = .idle; return }
            phase = .routing(operation)
            do {
                defer { frame.payload.resetBytes(in: frame.payload.indices) }
                try route(&frame)
            } catch { poison(); throw error }
            guard phase == .routing(operation) else {
                throw IPadStagedIngressError.invalidState
            }
            if !pending.isEmpty { phase = .waiting(operation); return }
            phase = .draining(operation)
            input = nil
        }
    }

    private func poison() {
        pending.removeAll(keepingCapacity: false)
        phase = .terminal
    }
}

public enum IPadSecureConnectionEffect: Sendable {
    case session(IPadSessionEffect)
    case prepareRecord(operation: UInt64)
    case activateRecords(operation: UInt64)
    case disposeRecords
}
/// Product owner for Session + Record activation + Frame + canonical CONTROL classification.
public final class IPadCanonicalSecureConnection {
    public let generation: UInt64
    public let side: UInt32
    public let mediaRole: UInt32
    private var handle: OpaquePointer?
    public init(generation: UInt64, localIdentity: String,
                side: UInt32 = UInt32(SC_SESSION_SIDE_RESPONDER),
                mediaRole: UInt32 = UInt32(SC_SESSION_MEDIA_ROLE_RECEIVER)) throws {
        let identity = Data(localIdentity.utf8)
        guard generation != 0, !identity.isEmpty, identity.count <= 128 else {
            throw IPadSessionError.invalidConfiguration
        }
        self.generation = generation; self.side = side; self.mediaRole = mediaRole
        var config = ScSecureConnectionConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScSecureConnectionConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.session.struct_size = UInt32(MemoryLayout<ScSessionConfigV1>.size)
        config.session.api_version = UInt32(SC_API_VERSION_V1)
        config.session.generation = generation
        config.session.first_operation_id = 2
        config.session.local_enrollment_key = 1
        config.session.side = side
        config.session.media_role = mediaRole
        config.session.origin = UInt32(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED)
        config.session.local_identity = Self.identity(identity)
        var created: OpaquePointer?
        let status = sc_secure_connection_new_v1(&config, &created)
        guard status == SC_OK, let created else { throw IPadSessionError.coreFailure(status) }
        handle = created
    }

    deinit { if let handle { precondition(sc_secure_connection_free_v1(handle) == SC_OK) } }
    public func apply(
        type: UInt32, configure: (inout ScSessionEventV1) -> Void = { _ in }
    ) throws -> [IPadSecureConnectionEffect] {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var event = ScSessionEventV1()
        event.struct_size = UInt32(MemoryLayout<ScSessionEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = type; event.presence = IPadCanonicalSession.Field.generation
        event.generation = generation; configure(&event)
        let status = sc_secure_connection_apply_session_v1(handle, &event)
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        return try takeEffects()
    }

    public func observeRecordVersion(_ version: UInt16) throws -> [IPadSecureConnectionEffect] {
        guard let handle, version != 0 else { throw IPadSessionError.invalidConfiguration }
        let status = sc_secure_connection_observe_record_version_v1(handle, generation, version)
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        return try takeEffects()
    }

    public func recordMaterialPrepared(
        operation: UInt64, secret: Data?, responder: Data?, initiator: Data?
    ) throws -> [IPadSecureConnectionEffect] {
        guard let handle, operation != 0 else { throw IPadSessionError.invalidConfiguration }
        let success = secret != nil || responder != nil || initiator != nil
        guard !success || (secret?.count == 32 && responder?.count == 32
            && initiator?.count == 32) else { throw IPadSessionError.invalidConfiguration }
        var value = ScSecureRecordMaterialV1()
        value.struct_size = UInt32(MemoryLayout<ScSecureRecordMaterialV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.generation = generation; value.operation = operation; value.success = success ? 1 : 0
        if let secret, let responder, let initiator {
            Self.copy(secret, into: &value.pair_secret)
            Self.copy(responder, into: &value.responder_challenge)
            Self.copy(initiator, into: &value.initiator_challenge)
        }
        defer { _ = withUnsafeMutableBytes(of: &value) {
            $0.initializeMemory(as: UInt8.self, repeating: 0)
        } }
        let status = sc_secure_connection_record_material_prepared_v1(handle, &value)
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        return try takeEffects()
    }
    public func recordsActivated(
        operation: UInt64, success: Bool
    ) throws -> [IPadSecureConnectionEffect] {
        guard let handle, operation != 0 else { throw IPadSessionError.invalidConfiguration }
        let status = sc_secure_connection_records_activated_v1(
            handle, generation, operation, success ? 1 : 0)
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        return try takeEffects()
    }

    public func sealFrame(channel: UInt8, flags: UInt8, payload: Data) throws -> Data {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var needed = 0
        let query = payload.withUnsafeBytes { sc_secure_connection_seal_frame_v1(
            handle, channel, flags, $0.bindMemory(to: UInt8.self).baseAddress,
            $0.count, nil, 0, &needed) }
        guard query == SC_BUFFER_TOO_SMALL, needed >= 6 else { throw IPadSessionError.coreFailure(query) }
        var output = Data(count: needed)
        let status = payload.withUnsafeBytes { input in output.withUnsafeMutableBytes { result in
            sc_secure_connection_seal_frame_v1(handle, channel, flags,
                input.bindMemory(to: UInt8.self).baseAddress, input.count,
                result.bindMemory(to: UInt8.self).baseAddress, result.count, &needed)
        } }
        guard status == SC_OK, needed == output.count else {
            output.resetBytes(in: output.indices); throw IPadSessionError.coreFailure(status)
        }
        return output
    }

    public func push(_ bytes: Data) throws -> IPadSecureInboundFrame? {
        guard !bytes.isEmpty else { throw IPadSessionError.invalidConfiguration }; return try pushOne(bytes)
    }
    public func advanceBufferedInbound() throws -> IPadSecureInboundFrame? { try pushOne(nil) }
    private func pushOne(_ bytes: Data?) throws -> IPadSecureInboundFrame? {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        let status: Int32
        if let bytes {
            status = bytes.withUnsafeBytes { sc_secure_connection_push_v1(
                handle, $0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
        } else {
            status = sc_secure_connection_push_v1(handle, nil, 0)
        }
        guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
        var view = ScSecureInboundViewV1()
        view.struct_size = UInt32(MemoryLayout<ScSecureInboundViewV1>.size)
        view.api_version = UInt32(SC_API_VERSION_V1)
        let next = sc_secure_connection_next_inbound_v1(handle, &view)
        if next == SC_NO_FRAME { return nil }
        guard next == SC_OK else { throw IPadSessionError.coreFailure(next) }
        guard view.struct_size == UInt32(MemoryLayout<ScSecureInboundViewV1>.size),
              view.api_version == UInt32(SC_API_VERSION_V1), view.generation != 0,
              view.control_present <= 1, view.reserved0 == 0, view.reserved1 == 0,
              view.reserved2 == 0, view.payload_length == 0 || view.payload != nil else {
            throw IPadSessionError.malformedCoreOutput
        }
        var payload = view.payload_length == 0 ? Data()
            : Data(bytes: view.payload!, count: view.payload_length)
        let control: IPadSecureControlEnvelope?
        if view.control_present == 1 {
            guard view.control.struct_size == UInt32(MemoryLayout<ScControlEnvelopeV1>.size),
                  view.control.api_version == UInt32(SC_API_VERSION_V1),
                  view.control.reserved0 == 0, view.control.reserved1 == 0 else {
                payload.resetBytes(in: payload.indices)
                throw IPadSessionError.malformedCoreOutput
            }
            control = .init(kind: view.control.kind, detail: view.control.detail)
        } else {
            control = nil
        }
        guard (view.channel == 0) == (control != nil) else {
            payload.resetBytes(in: payload.indices)
            throw IPadSessionError.malformedCoreOutput
        }
        let consumed = sc_secure_connection_consume_inbound_v1(handle, view.generation)
        guard consumed == SC_OK else {
            payload.resetBytes(in: payload.indices)
            throw IPadSessionError.coreFailure(consumed)
        }
        return .init(channel: view.channel, flags: view.flags, payload: payload, control: control)
    }
    public func snapshot() throws -> ScSecureConnectionSnapshotV1 {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var value = ScSecureConnectionSnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScSecureConnectionSnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_secure_connection_snapshot_v1(handle, &value)
        guard status == SC_OK, value.generation == generation, value.invariants_hold == 1 else {
            throw IPadSessionError.coreFailure(status)
        }
        return value
    }
    public func takeEffects() throws -> [IPadSecureConnectionEffect] {
        guard let handle else { throw IPadSessionError.invalidConfiguration }
        var result = [IPadSecureConnectionEffect]()
        while true {
            var value = ScSecureConnectionEffectV1()
            value.struct_size = UInt32(MemoryLayout<ScSecureConnectionEffectV1>.size)
            value.api_version = UInt32(SC_API_VERSION_V1)
            let status = sc_secure_connection_pop_effect_v1(handle, &value)
            if status == SC_NO_FRAME { return result }
            guard status == SC_OK else { throw IPadSessionError.coreFailure(status) }
            switch value.type {
            case UInt32(SC_SECURE_CONNECTION_EFFECT_SESSION_V1):
                result.append(.session(try IPadSessionEffect(value.session_effect, generation: generation)))
            case UInt32(SC_SECURE_CONNECTION_EFFECT_PREPARE_RECORD_CONTEXT_V1):
                result.append(.prepareRecord(operation: value.operation))
            case UInt32(SC_SECURE_CONNECTION_EFFECT_ACTIVATE_RECORDS_V1):
                result.append(.activateRecords(operation: value.operation))
            case UInt32(SC_SECURE_CONNECTION_EFFECT_DISPOSE_RECORDS_V1): result.append(.disposeRecords)
            default: throw IPadSessionError.malformedCoreOutput
            }
        }
    }
    private static func identity(_ bytes: Data) -> ScSessionPeerIdentityV1 {
        var value = ScSessionPeerIdentityV1(); value.length = UInt32(bytes.count)
        copy(bytes, into: &value.bytes); return value
    }
    private static func copy<T>(_ source: Data, into value: inout T) {
        withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: source) }
    }
}
