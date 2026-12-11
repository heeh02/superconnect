import SuperconnectCoreFFI

/// Pull-style binding for the portable single-active admission reducer. The caller remains the sole
/// owner and executes timer, close, claim, and release effects; this type performs no I/O or work.
public final class PortableAdmissionRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    public static var hasActiveABI: Bool {
        sc_mac_rust_admission_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    private let configuration: PortableAdmissionConfiguration
    private var handle: OpaquePointer?

    public init(configuration: PortableAdmissionConfiguration) throws {
        self.configuration = configuration
        guard Self.hasActiveABI else {
            throw PortableReceiverControlError.abiVersionMismatch
        }
        var input = ScAdmissionConfigV1()
        input.struct_size = UInt32(MemoryLayout<ScAdmissionConfigV1>.size)
        input.api_version = UInt32(SC_API_VERSION_V1)
        input.max_pending = configuration.maxPending
        input.reserved = 0
        var created: OpaquePointer?
        let status = sc_admission_new_v1(&input, &created)
        guard status == SC_OK else { throw Self.failure(status) }
        guard let created else { throw PortableReceiverControlError.coreFailure(Int32(SC_INTERNAL_ERROR)) }
        handle = created
    }

    deinit {
        if let handle { precondition(sc_admission_free_v1(handle) == SC_OK) }
    }

    public func apply(_ event: PortableAdmissionEvent) throws -> [PortableAdmissionEffect] {
        guard let handle else { throw PortableReceiverControlError.coreUnavailable }
        var input = Self.encode(event)
        var output = Array(repeating: ScAdmissionEffectV1(), count: 2)
        var written = 0
        var needed = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_admission_apply_v1(
                handle,
                &input,
                buffer.baseAddress,
                buffer.count,
                MemoryLayout<ScAdmissionEffectV1>.stride,
                &written,
                &needed
            )
        }
        if status == SC_BUFFER_TOO_SMALL {
            throw PortableReceiverControlError.effectCapacityExceeded(required: needed)
        }
        guard status == SC_OK else { throw Self.failure(status) }
        guard written == needed, written <= output.count else {
            throw PortableReceiverControlError.malformedEffect
        }
        return try output.prefix(written).map(Self.decode)
    }

    public func snapshot() throws -> PortableAdmissionSnapshot {
        guard let handle else { throw PortableReceiverControlError.coreUnavailable }
        var output = ScAdmissionSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScAdmissionSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_admission_snapshot_v1(handle, &output)
        guard status == SC_OK else { throw Self.failure(status) }
        return try Self.decode(output, configuration: configuration)
    }
}

private extension PortableAdmissionRuntime {
    static func encode(_ event: PortableAdmissionEvent) -> ScAdmissionEventV1 {
        var output = ScAdmissionEventV1()
        output.struct_size = UInt32(MemoryLayout<ScAdmissionEventV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        switch event {
        case .accepted(let owner):
            output.kind = UInt32(SC_ADMISSION_EVENT_ACCEPTED)
            output.owner = owner.rawValue
        case .pairingPrompt(let owner):
            output.kind = UInt32(SC_ADMISSION_EVENT_PAIRING_PROMPT)
            output.owner = owner.rawValue
        case .authenticated(let owner):
            output.kind = UInt32(SC_ADMISSION_EVENT_AUTHENTICATED)
            output.owner = owner.rawValue
        case .timedOut(let owner, let token):
            output.kind = UInt32(SC_ADMISSION_EVENT_TIMED_OUT)
            output.owner = owner.rawValue
            output.token = token.rawValue
        case .closed(let owner):
            output.kind = UInt32(SC_ADMISSION_EVENT_CLOSED)
            output.owner = owner.rawValue
        }
        return output
    }

    static func decode(_ input: ScAdmissionEffectV1) throws -> PortableAdmissionEffect {
        guard input.struct_size == MemoryLayout<ScAdmissionEffectV1>.stride,
              input.api_version == UInt32(SC_API_VERSION_V1),
              let owner = PortableAdmissionOwnerID(rawValue: input.owner) else {
            throw PortableReceiverControlError.malformedEffect
        }
        switch input.kind {
        case UInt32(SC_ADMISSION_EFFECT_ARM_TIMER):
            guard let token = PortableAdmissionTimerToken(rawValue: input.token),
                  let kind = PortableAdmissionTimerKind(rawValue: input.timer_kind),
                  input.timeout_ms > 0 else {
                throw PortableReceiverControlError.malformedEffect
            }
            return .armTimer(owner: owner, token: token, kind: kind, timeoutMs: input.timeout_ms)
        case UInt32(SC_ADMISSION_EFFECT_CANCEL_TIMER):
            guard input.timer_kind == UInt32(SC_ADMISSION_TIMER_NONE), input.timeout_ms == 0,
                  let token = PortableAdmissionTimerToken(rawValue: input.token) else {
                throw PortableReceiverControlError.malformedEffect
            }
            return .cancelTimer(owner: owner, token: token)
        case UInt32(SC_ADMISSION_EFFECT_CLAIM):
            try requireEmptyPayload(input)
            return .claim(owner: owner)
        case UInt32(SC_ADMISSION_EFFECT_REJECT_BUSY):
            try requireEmptyPayload(input)
            return .rejectBusy(owner: owner)
        case UInt32(SC_ADMISSION_EFFECT_REJECT_CAPACITY):
            try requireEmptyPayload(input)
            return .rejectCapacity(owner: owner)
        case UInt32(SC_ADMISSION_EFFECT_CLOSE):
            try requireEmptyPayload(input)
            return .close(owner: owner)
        case UInt32(SC_ADMISSION_EFFECT_PENDING_RELEASED):
            try requireEmptyPayload(input)
            return .pendingReleased(owner: owner)
        case UInt32(SC_ADMISSION_EFFECT_ACTIVE_RELEASED):
            try requireEmptyPayload(input)
            return .activeReleased(owner: owner)
        default:
            throw PortableReceiverControlError.malformedEffect
        }
    }

    static func requireEmptyPayload(_ input: ScAdmissionEffectV1) throws {
        guard input.timer_kind == UInt32(SC_ADMISSION_TIMER_NONE),
              input.token == 0, input.timeout_ms == 0 else {
            throw PortableReceiverControlError.malformedEffect
        }
    }

    static func decode(
        _ input: ScAdmissionSnapshotV1,
        configuration: PortableAdmissionConfiguration
    ) throws -> PortableAdmissionSnapshot {
        let reservedAreZero = withUnsafeBytes(of: input.reserved) { bytes in
            bytes.allSatisfy { $0 == 0 }
        }
        guard input.struct_size == MemoryLayout<ScAdmissionSnapshotV1>.size,
              input.api_version == UInt32(SC_API_VERSION_V1), reservedAreZero,
              input.max_pending == configuration.maxPending,
              input.pending_count <= input.max_pending else {
            throw PortableReceiverControlError.malformedSnapshot
        }
        let activeOwner: PortableAdmissionOwnerID?
        if input.active_owner == 0 {
            activeOwner = nil
        } else {
            guard let value = PortableAdmissionOwnerID(rawValue: input.active_owner) else {
                throw PortableReceiverControlError.malformedSnapshot
            }
            activeOwner = value
        }
        return PortableAdmissionSnapshot(
            activeOwner: activeOwner,
            pendingCount: input.pending_count,
            maxPending: input.max_pending
        )
    }

    static func failure(_ status: ScStatus) -> PortableReceiverControlError {
        .coreFailure(Int32(status))
    }
}
