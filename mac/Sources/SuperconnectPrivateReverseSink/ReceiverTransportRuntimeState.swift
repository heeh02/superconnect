import Foundation

extension MacReceiverTransportRuntime {
    func allocateOwnerOwned() -> MacReceiverTransportOwnerID? {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard let owner = MacReceiverTransportOwnerID(rawValue: nextOwnerID) else { return nil }
        nextOwnerID = nextOwnerID == UInt64.max ? 0 : nextOwnerID + 1
        return owner
    }

    func stopOwned() {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed else {
            shutdownOwned(notify: false)
            return
        }
        for owner in clients.keys.sorted(by: { $0.rawValue < $1.rawValue }) {
            guard releaseClientOwned(owner: owner, socketAlreadyClosed: false) else { return }
        }
        applyListenerOwned(.appStopped)
        guard !failedClosed else { return }
        timerDriver.cancelAll()
        socketDriver.stopAll()
    }

    func failClosedOwned(_ failure: MacReceiverTransportFailure) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed else { return }
        failedClosed = true
        shutdownOwned(notify: false)
        callbacks.onEvent(.fatalFailure(failure))
    }

    func shutdownOwned(notify: Bool) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        let current = clients.values.sorted { $0.owner.rawValue < $1.owner.rawValue }
        clients.removeAll()
        for client in current {
            client.closing = true
            releaseWireIngressOwned(client, notify: notify)
            client.socket.close()
            guard notify else { continue }
            switch client.phase {
            case .pending: callbacks.onEvent(.pendingClientReleased(owner: client.owner))
            case .active: callbacks.onEvent(.activeClientReleased(owner: client.owner))
            }
        }
        timerDriver.cancelAll()
        socketDriver.stopAll()
    }
}
