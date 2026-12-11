import Foundation
import SuperconnectCore

extension ConnectionCoordinator {
    /// Applies one authorized primary intent to one explicit device. Switching devices is ordered:
    /// restore the old topology, renegotiate that session as `.extend`, then promote the new target.
    func applyPrimaryDisplay(
        _ on: Bool,
        preferredDeviceID: String? = nil,
        primaryIntent: ProjectionIntent? = nil
    ) {
        if !on {
            let targetID = preferredDeviceID ?? primaryDisplayTargetID
                ?? requestedPrimaryDisplayTargetID
            requestedPrimaryDisplayTargetID = nil
            requestedPrimaryDisplayIntent = nil
            guard let targetID else {
                for pending in pendingPrimaryRestores.values {
                    pending.engine.setPrimaryDisplay(false)
                }
                return
            }
            if let pending = pendingPrimaryRestores[targetID] {
                pending.engine.setPrimaryDisplay(false)
                return
            }
            guard let target = conns[targetID] else {
                if primaryDisplayTargetID == targetID { primaryDisplayTargetID = nil }
                // An explicit desired target may be persisted while that device is offline. With no
                // live connection and no retained restore authority (handled above), OFF is already
                // physically true. Publish that exact device outcome so the UI can clear its persisted
                // per-device latch without touching or substituting another live connection.
                primaryDisplayStates[targetID] = .inactive
                return
            }
            primaryDisplayTransition = .restoringOld(targetID)
            target.engine.setPrimaryDisplay(false)
            return
        }

        guard let targetID = preferredDeviceID ?? requestedPrimaryDisplayTargetID,
              var primaryIntent, primaryIntent.mode == .primary else { return }
        primaryIntent.mode = .primary
        requestedPrimaryDisplayTargetID = targetID
        requestedPrimaryDisplayIntent = primaryIntent
        guard pendingPrimaryRestores.isEmpty else {
            for pending in pendingPrimaryRestores.values {
                pending.engine.setPrimaryDisplay(false)
            }
            return
        }
        if let oldID = primaryDisplayTargetID, oldID != targetID,
           let old = conns[oldID] {
            primaryDisplayTransition = .restoringOld(oldID)
            old.engine.setPrimaryDisplay(false)
            return
        }
        activateRequestedPrimaryDisplayIfPossible()
    }

    func handlePrimaryDisplayState(
        _ state: PrimaryDisplayActivationState,
        deviceID: String,
        connection: ManagedConnection
    ) {
        // During OFF/handoff, physical restore is only half the contract. Keep the UI at its prior
        // value until the same engine reports a connected EXTEND session, so it never claims OFF while
        // the peer still has a negotiated PRIMARY intent.
        if state != .inactive || primaryDisplayTransition == nil {
            primaryDisplayStates[deviceID] = state
        }
        switch state {
        case .active:
            primaryDisplayTargetID = deviceID
            if case .awaitingTargetDisplay(deviceID, _) = primaryDisplayTransition {
                primaryDisplayTransition = nil
            }
        case .restorationFailed:
            primaryDisplayTargetID = deviceID
            requestedPrimaryDisplayTargetID = deviceID
            requestedPrimaryDisplayIntent = connection.projectionIntent.mode == .primary
                ? connection.projectionIntent
                : nil
            // A graph request that triggered this restore remains the process mutation barrier. Keep
            // its requester identity across retries; successful OFF must still prove EXTEND and grant
            // that exact request before any fresh PRIMARY negotiation.
            if case .restoringForGraph(deviceID, let requester) = primaryDisplayTransition {
                primaryDisplayGraphRequesterID = requester
            } else {
                primaryDisplayTransition = nil
            }
        case .promotionFailed:
            if primaryDisplayTargetID == deviceID { primaryDisplayTargetID = nil }
            if requestedPrimaryDisplayTargetID == deviceID {
                requestedPrimaryDisplayTargetID = nil
                requestedPrimaryDisplayIntent = nil
            }
            primaryDisplayTransition = nil
        case .inactive:
            let graphRequester: String?
            switch primaryDisplayTransition {
            case .restoringOld(deviceID): graphRequester = nil
            case .restoringForGraph(deviceID, let requester): graphRequester = requester
            default:
                if primaryDisplayTargetID == deviceID,
                   let requester = primaryDisplayGraphRequesterID {
                    graphRequester = requester
                } else {
                    return
                }
            }
            if conns[deviceID] === connection {
                let request = setProjectionMode(.extend, for: connection)
                primaryDisplayTransition = .renegotiatingOld(
                    deviceID, request.revision, request.intent
                )
                if let graphRequester {
                    primaryDisplayGraphRequesterID = graphRequester
                }
                consumeCommitIfCurrent(connection, deviceID: deviceID)
            } else {
                finishOldPrimaryTransition(deviceID: deviceID)
            }
        case .busy:
            // This engine never acquired the global lease. Downgrade only this contender's negotiated
            // intent and preserve any different engine already reporting the active topology.
            connection.engine.setPrimaryDisplay(false)
            _ = setProjectionMode(.extend, for: connection)
            if requestedPrimaryDisplayTargetID == deviceID {
                requestedPrimaryDisplayTargetID = nil
                requestedPrimaryDisplayIntent = nil
            }
            primaryDisplayTargetID = primaryDisplayStates
                .filter { $0.value == .active && $0.key != deviceID }
                .map(\.key).sorted().first
            primaryDisplayTransition = nil
        case .waitingForDisplay:
            guard case .awaitingTargetDisplay(deviceID, let rejected) = primaryDisplayTransition,
                  let latest = connection.lastProjectionSessionCommit else { break }
            if latest != rejected {
                primaryDisplayTransition = .awaitingTargetDisplay(deviceID, latest)
                connection.engine.setPrimaryDisplay(true, requiring: latest)
            }
        }
    }

    func handleProjectionSessionCommit(
        _ commit: ProjectionSessionCommit,
        deviceID: String,
        connection: ManagedConnection
    ) {
        switch primaryDisplayTransition {
        case .renegotiatingOld(let expectedID, let revision, let intent)
            where expectedID == deviceID
                && revision == commit.requestRevision && intent == commit.intent:
            connection.engine.validateProjectionCommit(commit) { [weak self, weak connection] result in
                DispatchQueue.main.async {
                    guard let self, let connection,
                          result == .current,
                          self.managedConnection(deviceID: deviceID) === connection
                            || self.disconnectingConnections[deviceID] === connection
                            || self.pendingPrimaryRestores[deviceID] === connection,
                          connection.lastProjectionSessionCommit == commit,
                          self.primaryDisplayTransition
                            == .renegotiatingOld(deviceID, revision, intent) else { return }
                    self.finishOldPrimaryTransition(deviceID: deviceID)
                }
            }
        case .negotiatingTarget(let expectedID, let revision, let intent)
            where expectedID == deviceID
                && revision == commit.requestRevision && intent == commit.intent:
            if connection.pendingDisplayGraphMutation != nil
                || connection.engine.hasPendingDisplayGraphMutation {
                primaryDisplayTransition = .awaitingTargetDisplay(deviceID, commit)
                grantPendingDisplayMutationIfSafe(deviceID: deviceID, connection: connection)
            } else {
                // The coordinator match is deliberately weaker than HostConnection's lifeQ check,
                // which additionally fences exact generation and graph epoch at CG mutation time.
                // Retain this transition until the engine publishes active/typed failure; a queued
                // stale commit may otherwise consume the transition and strand the fresh commit.
                primaryDisplayTransition = .awaitingTargetDisplay(deviceID, commit)
                primaryDisplayTargetID = deviceID
                connection.engine.setPrimaryDisplay(true, requiring: commit)
            }
        case .awaitingTargetDisplay(let expectedID, let previous)
            where expectedID == deviceID && previous != commit:
            primaryDisplayTransition = .awaitingTargetDisplay(deviceID, commit)
            connection.engine.setPrimaryDisplay(true, requiring: commit)
        default:
            break
        }
    }

    func handleDisplayGraphMutationRequest(
        _ request: DisplayGraphMutationRequest,
        deviceID: String,
        connection: ManagedConnection
    ) {
        connection.pendingDisplayGraphMutation = request
        // Any app-owned VD mutation invalidates the full-display topology captured by a primary
        // token. Restore and prove EXTEND first; the pending request itself remains the serialization
        // barrier and retains its participant until completion.
        if let holderID = primaryDisplayTargetID,
           (primaryDisplayStates[holderID] == .active
            || managedConnection(deviceID: holderID)?.engine.hasRetainedPrimaryTopology == true) {
            primaryDisplayTransition = .restoringForGraph(holderID, deviceID)
            primaryDisplayGraphRequesterID = deviceID
            managedConnection(deviceID: holderID)?.engine.setPrimaryDisplay(false)
            return
        }
        grantPendingDisplayMutationIfSafe(deviceID: deviceID, connection: connection)
    }

    private func grantPendingDisplayMutationIfSafe(
        deviceID: String,
        connection: ManagedConnection
    ) {
        guard primaryDisplayStates.values.allSatisfy({ $0 != .active }),
              let request = pendingDisplayMutation(for: connection) else { return }
        let result = request.grant { [weak self, weak connection] queueDrained in
            guard let self, let connection else { return }
            connection.pendingDisplayGraphMutation = nil
            self.primaryDisplayTransition = nil
            if queueDrained {
                self.activateRequestedPrimaryDisplayIfPossible(forceSessionRefresh: true)
            }
        }
        if result == .retainedTopology {
            guard let holderID = primaryDisplayTargetID,
                  let holder = managedConnection(deviceID: holderID) else { return }
            primaryDisplayTransition = .restoringForGraph(holderID, deviceID)
            primaryDisplayGraphRequesterID = deviceID
            holder.engine.setPrimaryDisplay(false)
        }
    }

    private func pendingDisplayMutation(
        for connection: ManagedConnection
    ) -> DisplayGraphMutationRequest? {
        connection.pendingDisplayGraphMutation
    }

    private func finishOldPrimaryTransition(deviceID: String) {
        if primaryDisplayTargetID == deviceID { primaryDisplayTargetID = nil }
        primaryDisplayStates[deviceID] = .inactive
        primaryDisplayTransition = nil
        if let requesterID = primaryDisplayGraphRequesterID {
            primaryDisplayGraphRequesterID = nil
            if let requester = managedConnection(deviceID: requesterID) {
                grantPendingDisplayMutationIfSafe(
                    deviceID: requesterID, connection: requester
                )
            }
        } else {
            activateRequestedPrimaryDisplayIfPossible()
        }
    }

    func activateRequestedPrimaryDisplayIfPossible(forceSessionRefresh: Bool = false) {
        guard primaryDisplayTransition == nil, pendingPrimaryRestores.isEmpty,
              let targetID = requestedPrimaryDisplayTargetID,
              let intent = requestedPrimaryDisplayIntent,
              let target = conns[targetID] else { return }
        if let old = conns.values
            .filter({ $0.device.id != targetID && $0.projectionIntent.mode == .primary })
            .sorted(by: { $0.device.id < $1.device.id }).first {
            primaryDisplayTransition = .restoringOld(old.device.id)
            old.engine.setPrimaryDisplay(false)
            return
        }
        let request = setProjectionIntent(
            intent, for: target, forceSessionRefresh: forceSessionRefresh
        )
        primaryDisplayTransition = .negotiatingTarget(
            targetID, request.revision, request.intent
        )
        consumeCommitIfCurrent(target, deviceID: targetID)
    }

    private func setProjectionMode(
        _ mode: ProjectionMode,
        for connection: ManagedConnection
    ) -> (revision: UInt64, intent: ProjectionIntent) {
        var intent = connection.projectionIntent
        intent.mode = mode
        return setProjectionIntent(intent, for: connection)
    }

    private func setProjectionIntent(
        _ intent: ProjectionIntent,
        for connection: ManagedConnection,
        forceSessionRefresh: Bool = false
    ) -> (revision: UInt64, intent: ProjectionIntent) {
        if connection.projectionIntent == intent, !forceSessionRefresh {
            return (connection.projectionRequestRevision, intent)
        }
        connection.projectionIntent = intent
        let revision = forceSessionRefresh
            ? connection.engine.refreshProjectionIntent(intent)
            : connection.engine.requestProjectionIntent(intent)
        connection.projectionRequestRevision = revision
        return (revision, intent)
    }

    private func consumeCommitIfCurrent(
        _ connection: ManagedConnection,
        deviceID: String
    ) {
        guard let commit = connection.lastProjectionSessionCommit else { return }
        handleProjectionSessionCommit(commit, deviceID: deviceID, connection: connection)
    }

    private func managedConnection(deviceID: String) -> ManagedConnection? {
        conns[deviceID] ?? disconnectingConnections[deviceID]
            ?? pendingPrimaryRestores[deviceID] ?? shutdownRetainedConnections[deviceID]
    }
}

extension ConnectionCoordinator.PrimaryDisplayTransition {
    var deviceID: String {
        switch self {
        case .restoringOld(let id), .restoringForGraph(let id, _),
             .renegotiatingOld(let id, _, _),
             .negotiatingTarget(let id, _, _), .awaitingTargetDisplay(let id, _):
            return id
        }
    }
}
