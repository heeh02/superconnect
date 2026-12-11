import Foundation

extension ConnectionCoordinator {
    /// Detaches immediately from UI state; platform restore, producer drain and graph destruction
    /// continue asynchronously while this coordinator retains the engine and its subscriptions.
    func disconnect(deviceID id: String) {
        if let pending = pendingPrimaryRestores[id] {
            pending.engine.setPrimaryDisplay(false)
            return
        }
        guard let connection = detachLive(deviceID: id) else { return }
        disconnectingConnections[id] = connection
        beginAsyncDisconnect(connection, deviceID: id)
    }

    func resumePendingDisconnect(_ connection: ManagedConnection, deviceID id: String) {
        guard pendingPrimaryRestores[id] === connection else { return }
        pendingPrimaryRestores[id] = nil
        disconnectingConnections[id] = connection
        beginAsyncDisconnect(connection, deviceID: id)
    }

    private func beginAsyncDisconnect(_ connection: ManagedConnection, deviceID id: String) {
        connection.engine.disconnectAsync { [weak self, connection] outcome in
            connection.tunnel.close()
            DispatchQueue.main.async { [weak self, connection] in
                guard let self,
                      self.disconnectingConnections[id] === connection
                        || self.shutdownRetainedConnections[id] === connection else { return }
                switch outcome {
                case .restorePending:
                    if self.shutdownRetainedConnections[id] === connection {
                        // Shutdown stays deadline-bounded, but a restore failure is never declared
                        // complete. Keep the engine/subscriptions alive and retry physical restore
                        // while the app is still running; `.forAppOnly` remains the final process-exit
                        // safety net if the system call never succeeds before the deadline.
                        self.disconnectingConnections[id] = connection
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                            guard let self,
                                  self.shutdownRetainedConnections[id] === connection,
                                  self.disconnectingConnections[id] === connection else { return }
                            self.beginAsyncDisconnect(connection, deviceID: id)
                        }
                        return
                    }
                    self.disconnectingConnections[id] = nil
                    self.pendingPrimaryRestores[id] = connection
                    self.primaryDisplayStates[id] = .restorationFailed
                case .complete:
                    self.disconnectingConnections[id] = nil
                    self.finishDetached(connection, deviceID: id)
                }
            }
        }
    }

    /// Keeps graph subscriptions alive until shutdown mutations finish. Already-disconnecting links
    /// contribute bounded wait atoms instead of starting a second teardown.
    func takeShutdownWork() -> [AppShutdownWork] {
        var work: [AppShutdownWork] = Array(conns.keys).sorted().compactMap { id in
            guard let connection = detachLive(deviceID: id) else { return nil }
            primaryDisplayStates[id] = nil
            shutdownRetainedConnections[id] = connection
            let waiter = installShutdownDisconnect(connection, deviceID: id)
            return shutdownWaitWork(label: "source:\(id)", waiter: waiter)
        }
        for id in Array(pendingPrimaryRestores.keys).sorted() {
            guard let connection = pendingPrimaryRestores.removeValue(forKey: id) else { continue }
            primaryDisplayStates[id] = nil
            shutdownRetainedConnections[id] = connection
            let waiter = installShutdownDisconnect(connection, deviceID: id)
            work.append(shutdownWaitWork(label: "source-restore:\(id)", waiter: waiter))
        }
        for id in Array(disconnectingConnections.keys).sorted() {
            guard let connection = disconnectingConnections[id],
                  connection.shutdownWaiter == nil else { continue }
            let waiter = DispatchSemaphore(value: 0)
            connection.shutdownWaiter = waiter
            shutdownRetainedConnections[id] = connection
            work.append(AppShutdownWork(label: "source-disconnecting:\(id)") {
                _ = waiter.wait(timeout: .now() + 5)
            })
        }
        return work
    }

    private func installShutdownDisconnect(
        _ connection: ManagedConnection,
        deviceID id: String
    ) -> DispatchSemaphore {
        let waiter = connection.shutdownWaiter ?? DispatchSemaphore(value: 0)
        connection.shutdownWaiter = waiter
        disconnectingConnections[id] = connection
        beginAsyncDisconnect(connection, deviceID: id)
        return waiter
    }

    private func shutdownWaitWork(
        label: String,
        waiter: DispatchSemaphore
    ) -> AppShutdownWork {
        AppShutdownWork(label: label) { _ = waiter.wait(timeout: .now() + 5) }
    }

    private func detachLive(deviceID id: String) -> ManagedConnection? {
        guard let connection = conns.removeValue(forKey: id) else { return nil }
        connection.openGeneration &+= 1
        connection.openTask?.cancel()
        connection.openTask = nil
        clearPublishedConnectionState(for: id)
        return connection
    }

    private func finishDetached(_ connection: ManagedConnection, deviceID id: String) {
        if pendingPrimaryRestores[id] === connection { pendingPrimaryRestores[id] = nil }
        if disconnectingConnections[id] === connection { disconnectingConnections[id] = nil }
        if shutdownRetainedConnections[id] === connection {
            shutdownRetainedConnections[id] = nil
        }
        connection.bag.removeAll()
        primaryDisplayStates[id] = nil
        if primaryDisplayTargetID == id { primaryDisplayTargetID = nil }
        if primaryDisplayTransition?.deviceID == id { primaryDisplayTransition = nil }
        connection.shutdownWaiter?.signal()
        connection.shutdownWaiter = nil
        activateRequestedPrimaryDisplayIfPossible()
    }

}
