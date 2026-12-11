import Foundation

struct IPadMediaRecoveryIdentity: Equatable, Sendable {
    let generation: UInt64
    let recoveryID: UInt64
    let sourceFrameID: UInt64
}

struct IPadPreparedMediaRecoveryAnchor: Sendable {
    let identity: IPadMediaRecoveryIdentity
    let controlPayload: Data
}

enum IPadMediaRecoveryEffect: Equatable, Sendable {
    case pause(generation: UInt64, recoveryID: UInt64)
    case requestAnchor(generation: UInt64, recoveryID: UInt64, attempt: UInt32)
    case submitAnchor(IPadMediaRecoveryIdentity)
    case armTimer(generation: UInt64, recoveryID: UInt64, timerID: UInt64, attempt: UInt32)
    case cancelTimer(generation: UInt64, recoveryID: UInt64, timerID: UInt64)
    case resume(IPadMediaRecoveryIdentity)
    case fallback(generation: UInt64, recoveryID: UInt64?, reason: UInt32)
    case recovered(IPadMediaRecoveryIdentity)
}

struct IPadMediaRecoverySnapshot: Equatable, Sendable {
    let state: UInt32
    let generation: UInt64
    let recoveryID: UInt64?
    let timerID: UInt64?
    let sourceFrameID: UInt64?
    let auxiliaryActive: Bool
}

enum IPadMediaRecoveryError: Error {
    case invalidConfiguration
    case coreFailure(Int32)
    case malformedEffect
}

/// Serialized, value-only owner of one canonical Rust media-recovery transaction.
final class IPadSourceMediaRecoveryOwner {
    private let streamGeneration: UInt64
    private var handle: OpaquePointer?

    init(generation: UInt64) throws {
        guard generation != 0 else { throw IPadMediaRecoveryError.invalidConfiguration }
        streamGeneration = generation
        var config = ScMediaRecoveryConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScMediaRecoveryConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.barrier = UInt32(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT)
        config.max_attempts = 3
        config.stream_generation = generation
        config.first_recovery_id = 1
        config.first_timer_id = 1
        let status = sc_media_recovery_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else {
            throw IPadMediaRecoveryError.coreFailure(status)
        }
    }

    deinit {
        if let handle { precondition(sc_media_recovery_free_v1(handle) == SC_OK) }
    }

    func lossDetected() throws -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED),
                  generation: streamGeneration)
    }

    func anchorPrepared(_ identity: IPadMediaRecoveryIdentity) throws
        -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED), identity: identity)
    }

    func localSubmitted(_ identity: IPadMediaRecoveryIdentity) throws
        -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED), identity: identity)
    }

    func receiverAccepted(_ identity: IPadMediaRecoveryIdentity) throws
        -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED), identity: identity)
    }

    func receiverOutput(_ identity: IPadMediaRecoveryIdentity) throws
        -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT), identity: identity)
    }

    func timerFired(generation: UInt64, recoveryID: UInt64, timerID: UInt64) throws
        -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_TIMEOUT), generation: generation,
                  recoveryID: recoveryID, timerID: timerID)
    }

    func routeUnavailable() throws -> [IPadMediaRecoveryEffect] {
        try apply(type: UInt32(SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE),
                  generation: streamGeneration)
    }

    func snapshot() throws -> IPadMediaRecoverySnapshot {
        guard let handle else { throw IPadMediaRecoveryError.invalidConfiguration }
        var value = ScMediaRecoverySnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaRecoverySnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_media_recovery_snapshot_v1(handle, &value)
        guard status == SC_OK, value.reserved == 0 else {
            throw IPadMediaRecoveryError.coreFailure(status)
        }
        return .init(
            state: value.state, generation: value.generation,
            recoveryID: Self.nonzero(value.recovery_id),
            timerID: Self.nonzero(value.timer_id),
            sourceFrameID: Self.nonzero(value.source_frame_id),
            auxiliaryActive: value.auxiliary_active != 0)
    }

    private func apply(
        type: UInt32, generation: UInt64 = 0,
        recoveryID: UInt64 = 0, timerID: UInt64 = 0,
        sourceFrameID: UInt64 = 0, identity: IPadMediaRecoveryIdentity? = nil
    ) throws -> [IPadMediaRecoveryEffect] {
        guard let handle else { throw IPadMediaRecoveryError.invalidConfiguration }
        var event = ScMediaRecoveryEventV1()
        event.struct_size = UInt32(MemoryLayout<ScMediaRecoveryEventV1>.size)
        event.api_version = UInt32(SC_API_VERSION_V1)
        event.type = type
        event.generation = identity?.generation ?? generation
        event.recovery_id = identity?.recoveryID ?? recoveryID
        event.timer_id = timerID
        event.source_frame_id = identity?.sourceFrameID ?? sourceFrameID
        var output = Array(
            repeating: ScMediaRecoveryEffectV1(), count: Int(SC_MEDIA_RECOVERY_MAX_EFFECTS))
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_media_recovery_apply_v1(
                handle, &event, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        guard status == SC_OK, count <= output.count else {
            throw IPadMediaRecoveryError.coreFailure(status)
        }
        return try output.prefix(Int(count)).map(Self.effect)
    }

    private static func effect(_ value: ScMediaRecoveryEffectV1) throws
        -> IPadMediaRecoveryEffect {
        guard value.reserved == 0 else { throw IPadMediaRecoveryError.malformedEffect }
        let identity = IPadMediaRecoveryIdentity(
            generation: value.generation,
            recoveryID: value.recovery_id,
            sourceFrameID: value.source_frame_id)
        switch value.type {
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY):
            return .pause(generation: value.generation, recoveryID: value.recovery_id)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR):
            return .requestAnchor(
                generation: value.generation, recoveryID: value.recovery_id,
                attempt: value.value)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR):
            return .submitAnchor(identity)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT):
            return .armTimer(
                generation: value.generation, recoveryID: value.recovery_id,
                timerID: value.timer_id, attempt: value.value)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT):
            return .cancelTimer(
                generation: value.generation, recoveryID: value.recovery_id,
                timerID: value.timer_id)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY): return .resume(identity)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE):
            return .fallback(
                generation: value.generation, recoveryID: nonzero(value.recovery_id),
                reason: value.value)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED): return .recovered(identity)
        default: throw IPadMediaRecoveryError.malformedEffect
        }
    }

    private static func nonzero(_ value: UInt64) -> UInt64? { value == 0 ? nil : value }
}

enum IPadMediaRecoveryWireType: UInt32, Sendable {
    case anchor = 1, accepted = 2, output = 3
}

enum IPadMediaRecoveryWire {
    static func encode(_ type: IPadMediaRecoveryWireType,
                       identity: IPadMediaRecoveryIdentity) throws -> Data {
        var value = ScMediaRecoveryWireV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaRecoveryWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.message_type = type.rawValue
        value.generation = identity.generation
        value.recovery_id = identity.recoveryID
        value.source_frame_id = identity.sourceFrameID
        return try encode { output, capacity, needed in
            sc_media_recovery_wire_encode_v1(&value, output, capacity, needed)
        }
    }

    static func decode(_ payload: Data, expected: IPadMediaRecoveryWireType) throws
        -> IPadMediaRecoveryIdentity {
        var value = ScMediaRecoveryWireV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaRecoveryWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_media_recovery_wire_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &value)
        }
        guard status == SC_OK, value.message_type == expected.rawValue,
              value.reserved == 0 else { throw IPadMediaRecoveryError.coreFailure(status) }
        return .init(generation: value.generation, recoveryID: value.recovery_id,
                     sourceFrameID: value.source_frame_id)
    }

    static func encodeKeyframeRequest(reason: UInt32) throws -> Data {
        var value = ScKeyframeRequestWireV1()
        value.struct_size = UInt32(MemoryLayout<ScKeyframeRequestWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.reason = reason
        return try encode { output, capacity, needed in
            sc_keyframe_request_wire_encode_v1(&value, output, capacity, needed)
        }
    }

    static func decodeKeyframeRequest(_ payload: Data) throws -> UInt32 {
        var value = ScKeyframeRequestWireV1()
        value.struct_size = UInt32(MemoryLayout<ScKeyframeRequestWireV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes { bytes in
            sc_keyframe_request_wire_decode_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &value)
        }
        guard status == SC_OK, value.reserved == 0, value.reserved_u64 == 0 else {
            throw IPadMediaRecoveryError.coreFailure(status)
        }
        return value.reason
    }

    private static func encode(
        _ call: (_ output: UnsafeMutablePointer<UInt8>?, _ capacity: Int,
                 _ needed: UnsafeMutablePointer<Int>) -> Int32
    ) throws -> Data {
        var needed = 0
        guard call(nil, 0, &needed) == SC_BUFFER_TOO_SMALL, needed > 0 else {
            throw IPadMediaRecoveryError.malformedEffect
        }
        var output = Data(count: needed)
        let expected = needed
        let status = output.withUnsafeMutableBytes { bytes in
            call(bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, &needed)
        }
        guard status == SC_OK, needed == expected else {
            throw IPadMediaRecoveryError.coreFailure(status)
        }
        return output
    }
}
