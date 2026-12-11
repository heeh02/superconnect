import Foundation
import SuperconnectCore

extension MacPrivateReceiverService {
    /// Ends only the displayed authenticated peer owner. The listener and service lifetime remain
    /// running so a later source connection can be accepted without restarting the app.
    public func stopDisplayedPeer() {
        guard lifecycle == .running,
              let context = displayedContext,
              var record = exactRecord(context),
              !record.releaseRequested else { return }
        record.releaseRequested = true
        records[context.owner] = record
        let closePeer = { [weak self] in
            self?.sendPeerCloseThenRelease(context)
        }
        if inputOwnerContext == context {
            endInteractiveInput(reason: "peer_stop") { _ in closePeer() }
        } else if record.sessionReady {
            connection.sendInputReset(
                context: context,
                reason: "peer_stop",
                completion: { _ in closePeer() }
            )
        } else {
            closePeer()
        }
    }

    /// Sends one input event only for the currently displayed, Ready/Streaming owner. The UI
    /// remains responsible for the explicit interactive-mirror policy gate and hit testing.
    public func sendInput(
        _ event: InputEvent,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        guard lifecycle == .running,
              let context = displayedContext,
              let record = exactRecord(context),
              record.sessionReady,
              record.inputPolicy == .remoteControl,
              !record.releaseRequested,
              inputOwnershipState == .remote,
              inputOwnerContext == context,
              inputOwnership.snapshot().generation == inputLeaseGeneration else {
            completion?(.failedClosed)
            return
        }
        guard let leaseGeneration = inputLeaseGeneration else {
            completion?(.failedClosed)
            return
        }
        let sequence = nextInputSequence
        nextInputSequence = nextInputSequence == UInt64.max ? 1 : nextInputSequence + 1
        let effects = inputOwnership.apply(.input(
            generation: leaseGeneration,
            sequence: sequence,
            kind: .pointer
        ))
        guard effects.contains(where: {
            if case .forwardInput(
                let generation,
                let effectSequence,
                .pointer
            ) = $0 {
                return generation == leaseGeneration
                    && effectSequence == sequence
            }
            return false
        }) else {
            completion?(.failedClosed)
            return
        }
        connection.sendInput(context: context, event: event, completion: completion)
    }

    /// Clears peer-side input ownership for the currently displayed owner.
    public func sendInputReset(
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        endInteractiveInput(reason: reason, completion: completion)
    }

    /// Starts the Rust-owned input lease after the UI's explicit opt-in and the exact negotiated
    /// RemoteControl binding are both present. The AppKit view is the native capture driver.
    @discardableResult
    public func beginInteractiveInput() -> Bool {
        guard lifecycle == .running,
              let context = displayedContext,
              let record = exactRecord(context),
              record.inputPolicy == .remoteControl,
              record.sessionReady,
              !record.releaseRequested,
              videoView.nativeInputDriverReady else { return false }
        if inputOwnershipState == .remote, inputOwnerContext == context { return true }
        guard inputOwnershipState == .local else { return false }
        guard let leaseGeneration = allocateInputLeaseGeneration(
            for: context.sessionGeneration.rawValue
        ) else { return false }
        let effects = inputOwnership.apply(.begin(
            generation: leaseGeneration
        ))
        var driverOperationID: UInt64?
        for effect in effects {
            if case .installDriver(_, let operationID) = effect {
                driverOperationID = operationID
            }
        }
        guard let driverOperationID else {
            inputOwnershipState = .local
            return false
        }
        let readyEffects = inputOwnership.apply(.driverReady(
            generation: leaseGeneration,
            driverOperationID: driverOperationID
        ))
        inputOwnerContext = context
        inputLeaseGeneration = leaseGeneration
        inputOwnershipState = inputOwnership.snapshot().state
        nextInputSequence = 1
        _ = readyEffects
        return inputOwnershipState == .remote
    }

    /// Releases the Rust-owned input lease and waits for the authenticated reset send receipt.
    public func endInteractiveInput(
        reason: String,
        completion: ((MacPrivateReceiverConnectionCommandResult) -> Void)? = nil
    ) {
        guard let context = inputOwnerContext,
              let generation = inputLeaseGeneration,
              inputOwnership.snapshot().generation == generation else {
            inputOwnershipState = .local
            completion?(.failedClosed)
            return
        }
        let effects = inputOwnership.apply(.releaseRequested(generation: generation))
        inputOwnershipState = inputOwnership.snapshot().state
        var remoteResetID: UInt64?
        for effect in effects {
            switch effect {
            case .sendRemoteReset(_, let resetID):
                remoteResetID = resetID
            case .releaseDriver(_, let driverOperationID):
                pendingInputDriverRelease = (generation, driverOperationID)
            default: break
            }
        }
        if let remoteResetID {
            pendingInputReset = (generation, remoteResetID)
            connection.sendInputReset(
                context: context,
                reason: reason,
                completion: { [bridge] result in
                    bridge.inputResetCompleted(
                        context: context,
                        remoteResetID: remoteResetID,
                        result: result
                    )
                    completion?(result)
                }
            )
        }
        inputOwnershipState = inputOwnership.snapshot().state
    }

    func inputResetCompleted(
        context: MacPrivateSessionControlWireContext,
        remoteResetID: UInt64,
        result: MacPrivateReceiverConnectionCommandResult
    ) {
        guard let generation = inputLeaseGeneration,
              inputOwnerContext == context,
              inputOwnership.snapshot().generation == generation,
              pendingInputReset?.generation == generation,
              pendingInputReset?.resetID == remoteResetID else {
            return
        }
        let outcome: PortableInputResetOutcome = result == .applied ? .sent : .transportUnavailable
        let effects = inputOwnership.apply(.resetSendSettled(
            generation: generation,
            remoteResetID: remoteResetID,
            outcome: outcome
        ))
        for effect in effects {
            if case .releaseDriver(_, let driverOperationID) = effect {
                _ = inputOwnership.apply(.driverReleased(
                    generation: generation,
                    driverOperationID: driverOperationID
                ))
            }
        }
        if let pendingInputDriverRelease {
            _ = inputOwnership.apply(.driverReleased(
                generation: pendingInputDriverRelease.generation,
                driverOperationID: pendingInputDriverRelease.operationID
            ))
            self.pendingInputDriverRelease = nil
        }
        pendingInputReset = nil
        inputOwnerContext = nil
        inputLeaseGeneration = nil
        inputOwnershipState = inputOwnership.snapshot().state
    }

    /// A transport release is itself the terminal receipt for the remote reset. Do not discard
    /// the Rust reducer effects: leaving it in `releasing` would make the next owner permanently
    /// fail closed even though both the peer reset and native driver are already unreachable.
    private func settleInputConnectionLoss(generation: UInt64) {
        let effects = inputOwnership.apply(.connectionLost(generation: generation))
        var resetIDs = [UInt64]()
        var driverIDs = [UInt64]()
        for effect in effects {
            switch effect {
            case .sendRemoteReset(_, let resetID): resetIDs.append(resetID)
            case .releaseDriver(_, let driverID): driverIDs.append(driverID)
            default: break
            }
        }
        if let pendingInputReset,
           pendingInputReset.generation == generation {
            resetIDs.append(pendingInputReset.resetID)
        }
        if let pendingInputDriverRelease,
           pendingInputDriverRelease.generation == generation {
            driverIDs.append(pendingInputDriverRelease.operationID)
        }
        for resetID in Set(resetIDs) {
            _ = inputOwnership.apply(.resetSendSettled(
                generation: generation,
                remoteResetID: resetID,
                outcome: .transportUnavailable
            ))
        }
        for driverID in Set(driverIDs) {
            _ = inputOwnership.apply(.driverReleased(
                generation: generation,
                driverOperationID: driverID
            ))
        }
        pendingInputReset = nil
        pendingInputDriverRelease = nil
    }

    func releaseAllOwners(resetEmptyState: Bool = true) {
        let preservedEmptyDetail = emptyDetail
        let contexts = ownerOrder.compactMap { records[$0]?.context }
        for context in contexts { retireOwner(context) }
        activeContext = nil
        foregroundContext = nil
        if resetEmptyState {
            emptyDetail = nil
        } else {
            emptyDetail = preservedEmptyDetail
        }
        publishPresentation(force: false)
    }

    func requestRelease(_ context: MacPrivateSessionControlWireContext) {
        guard var record = exactRecord(context), !record.releaseRequested else { return }
        record.releaseRequested = true
        records[context.owner] = record
        if inputOwnerContext == context {
            endInteractiveInput(reason: "receiver_release")
        } else if record.sessionReady {
            connection.sendInputReset(
                context: context,
                reason: "receiver_release",
                completion: nil
            )
        }
        connection.release(context: context, completion: nil)
    }

    private func sendPeerCloseThenRelease(_ context: MacPrivateSessionControlWireContext) {
        connection.sendPeerClose(context: context) { [weak self] _ in
            self?.connection.release(context: context, completion: nil)
        }
    }

    func settleInputConnectionLossForOwner(_ context: MacPrivateSessionControlWireContext) {
        guard inputOwnerContext == context,
              let generation = inputOwnership.snapshot().generation else { return }
        settleInputConnectionLoss(generation: generation)
        inputOwnerContext = nil
        inputLeaseGeneration = nil
        inputOwnershipState = inputOwnership.snapshot().state
    }

    private func allocateInputLeaseGeneration(for sessionGeneration: UInt64) -> UInt64? {
        let candidate = max(nextInputLeaseGeneration, sessionGeneration)
        guard candidate > 0, candidate < UInt64.max else { return nil }
        nextInputLeaseGeneration = candidate + 1
        return candidate
    }
}
