import Foundation
import SuperconnectCore

extension MacReceiverTransportRuntime {
    @discardableResult
    func applyAdmissionOwned(_ event: PortableAdmissionEvent) -> Bool {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed, let admissionRuntime else { return false }
        do {
            let effects = try admissionRuntime.apply(event)
            admissionSnapshot = try admissionRuntime.snapshot()
            for effect in effects { executeAdmissionEffectOwned(effect) }
            return !failedClosed
        } catch {
            failClosedOwned(.invariantViolation("admission reducer: \(error)"))
            return false
        }
    }

    func executeAdmissionEffectOwned(_ effect: PortableAdmissionEffect) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        switch effect {
        case .armTimer(let portableOwner, let token, _, let timeoutMs):
            let owner = portableOwner.macReceiverTransport
            guard clients[owner] != nil else {
                failClosedOwned(.invariantViolation("timer effect referenced an unknown owner"))
                return
            }
            let key = ReceiverTransportTimerKey.admission(owner: owner, token: token)
            timerDriver.arm(key: key, delayMs: timeoutMs) { [weak self] in
                self?.applyAdmissionOwned(.timedOut(owner: portableOwner, token: token))
            }
        case .cancelTimer(let portableOwner, let token):
            timerDriver.cancel(key: .admission(
                owner: portableOwner.macReceiverTransport,
                token: token
            ))
        case .claim(let portableOwner):
            let owner = portableOwner.macReceiverTransport
            guard let client = clients[owner], client.phase == .pending, !client.closing,
                  admissionSnapshot.activeOwner == portableOwner else {
                failClosedOwned(.invariantViolation("claim effect did not identify a pending owner"))
                return
            }
            client.phase = .active
            callbacks.onEvent(.clientClaimedActive(owner: owner))
        case .rejectBusy(let portableOwner):
            rejectClientOwned(owner: portableOwner.macReceiverTransport, reason: .busy)
        case .rejectCapacity(let portableOwner):
            rejectClientOwned(owner: portableOwner.macReceiverTransport, reason: .capacity)
        case .close(let portableOwner):
            closeClientSocketOwned(owner: portableOwner.macReceiverTransport)
        case .pendingReleased(let portableOwner):
            releaseRecordOwned(owner: portableOwner.macReceiverTransport, expectedPhase: .pending)
        case .activeReleased(let portableOwner):
            releaseRecordOwned(owner: portableOwner.macReceiverTransport, expectedPhase: .active)
        }
    }

    func clientReadyOwned(owner: MacReceiverTransportOwnerID) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let client = clients[owner], !client.closing, !client.ready else { return }
        client.ready = true
        callbacks.onEvent(.clientReady(owner: owner))
    }

    func clientReceivedOwned(owner: MacReceiverTransportOwnerID, data: Data) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !data.isEmpty, let client = clients[owner], !client.closing else { return }
        processWireBytesOwned(owner: owner, client: client, data: data)
    }

    func clientClosedOwned(owner: MacReceiverTransportOwnerID, message: String?) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let client = clients[owner], !client.closing else { return }
        if let message { callbacks.onEvent(.connectionIssue(owner: owner, message: message)) }
        _ = releaseClientOwned(owner: owner, socketAlreadyClosed: true)
    }

    func sendOwned(
        _ data: Data,
        to owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportOwnerID, MacReceiverTransportSendResult) -> Void)?
    ) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed, let client = clients[owner], !client.closing else {
            callbacks.onSendCompleted(owner, .ownerUnavailable)
            completion?(owner, .ownerUnavailable)
            return
        }
        client.socket.send(data) { [weak self] message in
            guard let self else { return }
            let result = message.map(MacReceiverTransportSendResult.failed) ?? .sent
            self.callbacks.onSendCompleted(owner, result)
            completion?(owner, result)
        }
    }

    @discardableResult
    func releaseClientOwned(
        owner: MacReceiverTransportOwnerID,
        socketAlreadyClosed: Bool
    ) -> Bool {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let client = clients[owner] else { return true }
        client.closing = true
        let socket = client.socket
        guard applyAdmissionOwned(.closed(owner: owner.portable)) else { return false }
        guard clients[owner] == nil else {
            failClosedOwned(.invariantViolation("closed owner was not released by admission"))
            return false
        }
        if !socketAlreadyClosed { socket.close() }
        return true
    }

    func closeClientSocketOwned(owner: MacReceiverTransportOwnerID) {
        guard let client = clients[owner] else {
            failClosedOwned(.invariantViolation("close effect referenced an unknown owner"))
            return
        }
        client.closing = true
        client.socket.close()
    }

    func rejectClientOwned(
        owner: MacReceiverTransportOwnerID,
        reason: MacReceiverTransportRejection
    ) {
        guard let client = clients.removeValue(forKey: owner) else {
            failClosedOwned(.invariantViolation("reject effect referenced an unknown owner"))
            return
        }
        client.closing = true
        releaseWireIngressOwned(client)
        client.socket.close()
        callbacks.onEvent(.clientRejected(owner: owner, reason: reason))
    }

    func releaseRecordOwned(
        owner: MacReceiverTransportOwnerID,
        expectedPhase: MacReceiverTransportClientPhase
    ) {
        guard let client = clients.removeValue(forKey: owner), client.phase == expectedPhase else {
            failClosedOwned(.invariantViolation("release effect phase did not match its owner"))
            return
        }
        client.closing = true
        releaseWireIngressOwned(client)
        switch expectedPhase {
        case .pending: callbacks.onEvent(.pendingClientReleased(owner: owner))
        case .active: callbacks.onEvent(.activeClientReleased(owner: owner))
        }
    }
}
