import SuperconnectCoreFFI

/// Single-owner value-only bridge to the universal receiver progress reducer.
///
/// The owner must serialize access. This object retains no media payload, codec, surface, socket,
/// callback, UI, clock or thread. In particular, it never turns `renderCalled` into `presented`.
public final class PortableReceiverProgressRuntime {
    public static var usesPortableCore: Bool {
        true
    }

    public static var hasActiveABI: Bool {
        sc_mac_rust_receiver_progress_active_marker() == UInt32(SC_API_VERSION_V1)
    }

    private var handle: OpaquePointer?

    public convenience init(
        maxTrackedFrames: UInt32 = 64,
        generation: UInt64,
        startedAtUS: UInt64
    ) throws {
        try self.init(
            maxTrackedFrames: maxTrackedFrames,
            generation: generation,
            startedAtUS: startedAtUS,
            activeABIVersionForTesting: nil
        )
    }

    init(
        maxTrackedFrames: UInt32,
        generation: UInt64,
        startedAtUS: UInt64,
        activeABIVersionForTesting: UInt32?
    ) throws {
        guard maxTrackedFrames > 0, maxTrackedFrames <= 64,
              generation != 0, startedAtUS != 0 else {
            throw PortableReceiverProgressError.invalidConfiguration
        }
        let expected = UInt32(SC_API_VERSION_V1)
        let actual = activeABIVersionForTesting
            ?? sc_mac_rust_receiver_progress_active_marker()
        guard actual == expected else {
            throw PortableReceiverProgressError.unsupportedABI(expected: expected, actual: actual)
        }
        var config = PortableReceiverProgressCodec.config(
            maxTrackedFrames: maxTrackedFrames,
            generation: generation,
            startedAtUS: startedAtUS
        )
        var created: OpaquePointer?
        let status = sc_receiver_progress_new_v1(&config, &created)
        guard status == SC_OK else { throw Self.failure(status) }
        guard let created else { throw PortableReceiverProgressError.malformedResult }
        handle = created
    }

    deinit {
        if let handle {
            precondition(sc_receiver_progress_free_v1(handle) == SC_OK)
        }
    }

    public func apply(
        _ input: PortableReceiverProgressEvent
    ) throws -> PortableReceiverProgressEffect {
        guard let handle else { throw PortableReceiverProgressError.unavailable }
        var event = PortableReceiverProgressCodec.event(input)
        var output = PortableReceiverProgressCodec.effectSlot()
        let status = sc_receiver_progress_apply_v1(handle, &event, &output)
        guard status == SC_OK else { throw Self.failure(status) }
        return try PortableReceiverProgressCodec.effect(output)
    }

    public func snapshot(observedAtUS: UInt64) throws -> PortableReceiverProgressSnapshot {
        guard let handle else { throw PortableReceiverProgressError.unavailable }
        var output = PortableReceiverProgressCodec.snapshotSlot()
        let status = sc_receiver_progress_snapshot_v1(handle, observedAtUS, &output)
        guard status == SC_OK else { throw Self.failure(status) }
        return try PortableReceiverProgressCodec.snapshot(output)
    }
}

private extension PortableReceiverProgressRuntime {
    static func failure(_ status: ScStatus) -> PortableReceiverProgressError {
        .coreFailure(Int32(status))
    }
}
