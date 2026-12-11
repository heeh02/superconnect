import SuperconnectCoreFFI

/// Single main-actor owner of the private receiver's Rust presentation handle.
@MainActor
public final class MacPrivateReceiverPresentationRuntime {
    public static var hasActiveABI: Bool {
        macPrivateReceiverPresentationActiveMarkerV1() == activeABIVersion
    }

    public private(set) var snapshot: MacPrivateReceiverPresentationSnapshot
    public private(set) var failedClosed = false

    private var handle: OpaquePointer?

    public init(inputReturnSupported: Bool) throws {
        snapshot = .unavailable(inputReturnSupported: inputReturnSupported)
        let actual = macPrivateReceiverPresentationActiveMarkerV1()
        guard actual == Self.activeABIVersion else {
            throw MacPrivateReceiverPresentationError.unsupportedABI(
                expected: Self.activeABIVersion,
                actual: actual
            )
        }
        var config = MacPrivateReceiverPresentationCodec.config(
            inputReturnSupported: inputReturnSupported
        )
        var created: OpaquePointer?
        let status = sc_receiver_presentation_new_v1(&config, &created)
        guard status == SC_OK else { throw Self.failure(status) }
        guard let created else { throw MacPrivateReceiverPresentationError.malformedResult }
        handle = created
        do {
            var output = MacPrivateReceiverPresentationCodec.snapshotSlot()
            let snapshotStatus = sc_receiver_presentation_snapshot_v1(created, &output)
            guard snapshotStatus == SC_OK else { throw Self.failure(snapshotStatus) }
            snapshot = try MacPrivateReceiverPresentationCodec.snapshot(output)
        } catch {
            _ = sc_receiver_presentation_free_v1(created)
            handle = nil
            throw error
        }
    }

    deinit {
        if let handle { _ = sc_receiver_presentation_free_v1(handle) }
    }

    @discardableResult
    public func apply(
        _ fact: MacPrivateReceiverPresentationFact
    ) -> MacPrivateReceiverPresentationUpdate {
        guard !failedClosed, let handle else { return failedUpdate() }
        var event = MacPrivateReceiverPresentationCodec.event(fact)
        var output = MacPrivateReceiverPresentationCodec.updateSlot()
        let status = sc_receiver_presentation_apply_v1(handle, &event, &output)
        guard status == SC_OK else {
            failClosed()
            return failedUpdate()
        }
        do {
            let update = try MacPrivateReceiverPresentationCodec.update(output)
            snapshot = update.snapshot
            return update
        } catch {
            failClosed()
            return failedUpdate()
        }
    }
}

private extension MacPrivateReceiverPresentationRuntime {
    static var activeABIVersion: UInt32 {
        UInt32(SC_API_VERSION_V1)
    }

    func failedUpdate() -> MacPrivateReceiverPresentationUpdate {
        .init(
            accepted: false,
            changed: false,
            rejection: .coreUnavailable,
            snapshot: snapshot
        )
    }

    func failClosed() {
        guard !failedClosed else { return }
        failedClosed = true
        if let handle { _ = sc_receiver_presentation_free_v1(handle) }
        handle = nil
        snapshot = .unavailable(inputReturnSupported: snapshot.inputReturnSupported)
    }

    static func failure(_ status: ScStatus) -> MacPrivateReceiverPresentationError {
        .coreFailure(Int32(status))
    }
}

/// Experimental receiver proof. It validates all four presentation ABI calls before returning V1.
@_cdecl("sc_mac_private_receiver_presentation_active_marker_v1")
@inline(never)
public func macPrivateReceiverPresentationActiveMarkerV1() -> UInt32 {
    var config = MacPrivateReceiverPresentationCodec.config(inputReturnSupported: true)
    var created: OpaquePointer?
    guard sc_receiver_presentation_new_v1(&config, &created) == SC_OK,
          let created else { return 0 }
    var event = MacPrivateReceiverPresentationCodec.event(.listenerStarting)
    var updateSlot = MacPrivateReceiverPresentationCodec.updateSlot()
    let applyStatus = sc_receiver_presentation_apply_v1(created, &event, &updateSlot)
    var snapshotSlot = MacPrivateReceiverPresentationCodec.snapshotSlot()
    let snapshotStatus = sc_receiver_presentation_snapshot_v1(created, &snapshotSlot)
    let decodedUpdate = try? MacPrivateReceiverPresentationCodec.update(updateSlot)
    let decodedSnapshot = try? MacPrivateReceiverPresentationCodec.snapshot(snapshotSlot)
    let freeStatus = sc_receiver_presentation_free_v1(created)
    guard applyStatus == SC_OK,
          snapshotStatus == SC_OK,
          freeStatus == SC_OK,
          decodedUpdate?.accepted == true,
          decodedUpdate?.snapshot == decodedSnapshot,
          decodedSnapshot?.phase == .listening else { return 0 }
    return UInt32(SC_API_VERSION_V1)
}
