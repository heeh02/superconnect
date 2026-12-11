import SuperconnectCoreFFI

public struct PortableRecoveryIdentity: Equatable, Sendable {
    public let generation: UInt64
    public let recoveryID: UInt64
    public let sourceFrameID: UInt64

    public init(generation: UInt64, recoveryID: UInt64, sourceFrameID: UInt64) {
        self.generation = generation
        self.recoveryID = recoveryID
        self.sourceFrameID = sourceFrameID
    }
}


public enum PortableMediaRecoveryFallback: UInt32, Equatable, Sendable {
    case attemptsExhausted = 1
    case identifierExhausted
    case routeUnavailable
}

public enum PortableMediaRecoveryEvent: Equatable, Sendable {
    case lossDetected(generation: UInt64)
    case anchorPrepared(PortableRecoveryIdentity)
    case localSubmitted(PortableRecoveryIdentity)
    case receiverAccepted(PortableRecoveryIdentity)
    case receiverOutput(PortableRecoveryIdentity)
    case timeout(generation: UInt64, recoveryID: UInt64, timerID: UInt64)
    case generationChanged(UInt64)
    case routeUnavailable(UInt64)
}

public enum PortableMediaRecoveryEffect: Equatable, Sendable {
    case pauseAuxiliary(generation: UInt64, recoveryID: UInt64)
    case requestReliableAnchor(generation: UInt64, recoveryID: UInt64, attempt: UInt32)
    case submitReliableAnchor(PortableRecoveryIdentity)
    case armTimeout(generation: UInt64, recoveryID: UInt64, timerID: UInt64, attempt: UInt32)
    case cancelTimeout(generation: UInt64, recoveryID: UInt64, timerID: UInt64)
    case resumeAuxiliary(PortableRecoveryIdentity)
    case fallbackReliable(generation: UInt64, recoveryID: UInt64?, reason: PortableMediaRecoveryFallback)
    case notifyRecovered(PortableRecoveryIdentity)
}

public struct PortableMediaRecoverySnapshot: Equatable, Sendable {
    public let state: UInt32
    public let auxiliaryActive: Bool
    public let generation: UInt64
    public let recoveryID: UInt64?
    public let timerID: UInt64?
    public let sourceFrameID: UInt64?
    public let attempt: UInt32?
}

public enum PortableMediaRecoveryError: Error, Equatable {
    case invalidConfiguration
    case unavailable
    case coreFailure(Int32)
    case malformedEffect
}

/// Value-only binding for the universal reliable-anchor transaction reducer. The platform retains
/// every encoder, socket, timer and callback; the opaque handle is serialized by its owning driver.
public final class PortableMediaRecoveryRuntime {
    public static var hasActiveABI: Bool {
        sc_mac_rust_media_recovery_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    private var handle: OpaquePointer?

    public init(generation: UInt64, maxAttempts: UInt32 = 3,
                firstRecoveryID: UInt64 = 1, firstTimerID: UInt64 = 1) throws {
        guard Self.hasActiveABI, generation != 0, maxAttempts > 0,
              maxAttempts <= UInt32(SC_MEDIA_RECOVERY_MAX_ATTEMPTS),
              firstRecoveryID != 0, firstTimerID != 0 else {
            throw Self.hasActiveABI ? PortableMediaRecoveryError.invalidConfiguration : .unavailable
        }
        var config = ScMediaRecoveryConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScMediaRecoveryConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.barrier = UInt32(SC_MEDIA_RECOVERY_BARRIER_RECEIVER_OUTPUT)
        config.max_attempts = maxAttempts
        config.stream_generation = generation
        config.first_recovery_id = firstRecoveryID
        config.first_timer_id = firstTimerID
        let status = sc_media_recovery_new_v1(&config, &handle)
        guard status == SC_OK, handle != nil else { throw Self.failure(status) }
    }

    deinit {
        if let handle { precondition(sc_media_recovery_free_v1(handle) == SC_OK) }
    }

    public func apply(_ input: PortableMediaRecoveryEvent) throws -> [PortableMediaRecoveryEffect] {
        var event = Self.event(input)
        var output = Array(repeating: ScMediaRecoveryEffectV1(),
                           count: Int(SC_MEDIA_RECOVERY_MAX_EFFECTS))
        var count: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_media_recovery_apply_v1(
                handle, &event, buffer.baseAddress, UInt32(buffer.count), &count)
        }
        guard status == SC_OK else { throw Self.failure(status) }
        guard count <= output.count else { throw PortableMediaRecoveryError.malformedEffect }
        return try output.prefix(Int(count)).map(Self.effect)
    }

    public func snapshot() throws -> PortableMediaRecoverySnapshot {
        var value = ScMediaRecoverySnapshotV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaRecoverySnapshotV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_media_recovery_snapshot_v1(handle, &value)
        guard status == SC_OK else { throw Self.failure(status) }
        return PortableMediaRecoverySnapshot(
            state: value.state, auxiliaryActive: value.auxiliary_active != 0,
            generation: value.generation, recoveryID: Self.nonzero(value.recovery_id),
            timerID: Self.nonzero(value.timer_id), sourceFrameID: Self.nonzero(value.source_frame_id),
            attempt: value.attempt == 0 ? nil : value.attempt)
    }
}

private extension PortableMediaRecoveryRuntime {
    static func event(_ input: PortableMediaRecoveryEvent) -> ScMediaRecoveryEventV1 {
        var value = ScMediaRecoveryEventV1()
        value.struct_size = UInt32(MemoryLayout<ScMediaRecoveryEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        switch input {
        case .lossDetected(let generation):
            value.type = UInt32(SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED); value.generation = generation
        case .anchorPrepared(let identity):
            fill(&value, UInt32(SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED), identity)
        case .localSubmitted(let identity):
            fill(&value, UInt32(SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED), identity)
        case .receiverAccepted(let identity):
            fill(&value, UInt32(SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED), identity)
        case .receiverOutput(let identity):
            fill(&value, UInt32(SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT), identity)
        case .timeout(let generation, let recoveryID, let timerID):
            value.type = UInt32(SC_MEDIA_RECOVERY_EVENT_TIMEOUT); value.generation = generation
            value.recovery_id = recoveryID; value.timer_id = timerID
        case .generationChanged(let generation):
            value.type = UInt32(SC_MEDIA_RECOVERY_EVENT_STREAM_GENERATION_CHANGED)
            value.generation = generation
        case .routeUnavailable(let generation):
            value.type = UInt32(SC_MEDIA_RECOVERY_EVENT_ROUTE_UNAVAILABLE)
            value.generation = generation
        }
        return value
    }

    static func fill(_ value: inout ScMediaRecoveryEventV1, _ type: UInt32,
                     _ identity: PortableRecoveryIdentity) {
        value.type = type; value.generation = identity.generation
        value.recovery_id = identity.recoveryID; value.source_frame_id = identity.sourceFrameID
    }

    static func effect(_ value: ScMediaRecoveryEffectV1) throws -> PortableMediaRecoveryEffect {
        let identity = PortableRecoveryIdentity(
            generation: value.generation, recoveryID: value.recovery_id,
            sourceFrameID: value.source_frame_id)
        switch value.type {
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY):
            return .pauseAuxiliary(generation: value.generation, recoveryID: value.recovery_id)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR):
            return .requestReliableAnchor(
                generation: value.generation, recoveryID: value.recovery_id, attempt: value.value)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR):
            return .submitReliableAnchor(identity)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT):
            return .armTimeout(generation: value.generation, recoveryID: value.recovery_id,
                               timerID: value.timer_id, attempt: value.value)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT):
            return .cancelTimeout(generation: value.generation, recoveryID: value.recovery_id,
                                  timerID: value.timer_id)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY):
            return .resumeAuxiliary(identity)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_FALLBACK_RELIABLE):
            guard let reason = PortableMediaRecoveryFallback(rawValue: value.value) else {
                throw PortableMediaRecoveryError.malformedEffect
            }
            return .fallbackReliable(generation: value.generation,
                                     recoveryID: nonzero(value.recovery_id), reason: reason)
        case UInt32(SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED):
            return .notifyRecovered(identity)
        default:
            throw PortableMediaRecoveryError.malformedEffect
        }
    }

    static func nonzero(_ value: UInt64) -> UInt64? { value == 0 ? nil : value }
    static func failure(_ status: ScStatus) -> PortableMediaRecoveryError {
        .coreFailure(Int32(status))
    }
}
