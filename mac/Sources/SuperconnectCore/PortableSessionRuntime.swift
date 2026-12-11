import SuperconnectCoreFFI

/// Single-owner, pull-style binding for the portable session reducer. The caller serializes access,
/// executes every returned effect, and reports typed completions. This object owns no callback,
/// queue, thread, transport, wire payload, crypto implementation, credential store, or UI object.
public final class PortableSessionRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    public static var hasActiveABI: Bool {
        sc_mac_rust_session_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    public let configuration: PortableSessionConfiguration
    public var generation: PortableSessionGeneration { configuration.generation }
    public var localEnrollmentKey: PortableSessionArtifactID {
        configuration.localEnrollmentKey
    }

    private var handle: OpaquePointer?

    public init(configuration: PortableSessionConfiguration) throws {
        self.configuration = configuration
        guard Self.hasActiveABI else { throw PortableSessionError.abiVersionMismatch }
        var input = PortableSessionFFICodec.encodeConfiguration(configuration)
        var created: OpaquePointer?
        let status = sc_session_new_v1(&input, &created)
        guard status == SC_OK else { throw Self.failure(status) }
        guard let created else { throw PortableSessionError.coreFailure(Int32(SC_INTERNAL_ERROR)) }
        handle = created
        do {
            _ = try snapshot()
        } catch {
            handle = nil
            precondition(sc_session_free_v1(created) == SC_OK)
            throw error
        }
    }

    deinit {
        if let handle { precondition(sc_session_free_v1(handle) == SC_OK) }
    }

    public func apply(
        _ event: PortableSessionEvent,
        generation eventGeneration: PortableSessionGeneration? = nil
    ) throws -> [PortableSessionEffect] {
        guard let handle else { throw PortableSessionError.coreUnavailable }
        var input = PortableSessionFFICodec.encodeEvent(
            event,
            generation: eventGeneration ?? configuration.generation
        )
        var output = Array(
            repeating: ScSessionEffectV1(),
            count: Int(SC_SESSION_MAX_EFFECTS_V1)
        )
        var written: UInt32 = 0
        var needed: UInt32 = 0
        let status = output.withUnsafeMutableBufferPointer { buffer in
            sc_session_apply_v1(
                handle,
                &input,
                buffer.baseAddress,
                UInt32(buffer.count),
                &written,
                &needed
            )
        }
        if status == SC_BUFFER_TOO_SMALL {
            throw PortableSessionError.effectCapacityExceeded(required: Int(needed))
        }
        guard status == SC_OK else { throw Self.failure(status) }
        guard needed == UInt32(SC_SESSION_MAX_EFFECTS_V1), written <= needed else {
            throw PortableSessionError.malformedEffect
        }
        let effects = try output.prefix(Int(written)).map(PortableSessionFFICodec.decodeEffect)
        try validateSemantics(effects)
        return effects
    }

    public func snapshot() throws -> PortableSessionSnapshot {
        guard let handle else { throw PortableSessionError.coreUnavailable }
        var output = ScSessionSnapshotV1()
        output.struct_size = UInt32(MemoryLayout<ScSessionSnapshotV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_session_snapshot_v1(handle, &output)
        guard status == SC_OK else { throw Self.failure(status) }
        return try PortableSessionFFICodec.decodeSnapshot(output, configuration: configuration)
    }

    public func phase() throws -> PortableSessionPhase { try snapshot().phase }
}

private extension PortableSessionRuntime {
    func validateSemantics(_ effects: [PortableSessionEffect]) throws {
        for effect in effects {
            if let generation = effect.generation,
               generation != configuration.generation {
                throw PortableSessionError.malformedEffect
            }
            if let key = effect.localEnrollmentKey,
               key != configuration.localEnrollmentKey {
                throw PortableSessionError.malformedEffect
            }
            if let role = effect.mediaRole, role != configuration.mediaRole {
                throw PortableSessionError.malformedEffect
            }
            switch effect.kind {
            case .sendHello:
                guard effect.identity == configuration.localIdentity,
                      effect.authVersion == 1 else {
                    throw PortableSessionError.malformedEffect
                }
            case .sendHelloAck:
                guard effect.identity == configuration.localIdentity,
                      effect.authVersion == 1,
                      effect.challenge != nil,
                      effect.enrollment == (effect.localEnrollmentKey != nil) else {
                    throw PortableSessionError.malformedEffect
                }
            case .submitFinalHelloAck:
                guard effect.identity == configuration.localIdentity else {
                    throw PortableSessionError.malformedEffect
                }
            default:
                break
            }
        }
    }

    static func failure(_ status: ScStatus) -> PortableSessionError {
        status == SC_UNSUPPORTED_VERSION
            ? .abiVersionMismatch
            : .coreFailure(Int32(status))
    }
}
