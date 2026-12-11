import Foundation
import SuperconnectCore

extension HostConnection {
    func armOpticalEvidenceExpirationIfNeeded() {
        guard let lease = opticalEvidenceSessionLease else { return }
        let remaining = lease.remainingMonotonicNanoseconds()
        let clamped = Int(min(remaining, UInt64(Int.max)))
        lifeQ.asyncAfter(deadline: .now() + .nanoseconds(clamped)) { [weak self, weak lease] in
            guard let self, let lease, lease.expireIfNeeded() else { return }
            self.failOpticalEvidenceSession("expired")
        }
    }

    func registerOpticalEvidenceSessionOpen(generation: Int) -> Bool {
        guard let lease = opticalEvidenceSessionLease else { return true }
        do {
            try lease.registerSessionOpen(hostConnectionGeneration: generation)
            return true
        } catch {
            failOpticalEvidenceSession("session-open")
            return false
        }
    }

    func authorizeOpticalEvidenceIfRequested(session: Session, generation: Int) -> Bool {
        guard let lease = opticalEvidenceSessionLease else { return true }
        do {
            try lease.authorizeAuthenticatedPeer(
                peerIdentity: session.peerId,
                hostConnectionGeneration: generation,
                hasAuthenticatedRecords: session.hasAuthenticatedRecords
            )
            HostConnectionDiagnostics.write(
                "optical evidence authenticated binding=\(lease.bindingHashForDiagnostics.prefix(12))"
            )
            return true
        } catch {
            failOpticalEvidenceSession("handshake-binding")
            return false
        }
    }

    /// Returns true when evidence mode consumed the transition and made the connection terminal.
    @discardableResult
    func terminateOpticalEvidenceForTransition(
        _ transition: MacOpticalEvidenceDisallowedTransition
    ) -> Bool {
        guard let lease = opticalEvidenceSessionLease else { return false }
        _ = lease.terminateForDisallowedTransition(transition)
        failOpticalEvidenceSession(transition.rawValue)
        return true
    }

    func failOpticalEvidenceSession(_ reason: String) {
        guard let lease = opticalEvidenceSessionLease, running else { return }
        HostConnectionDiagnostics.write(
            "optical evidence terminal reason=\(reason) binding=\(lease.bindingHashForDiagnostics.prefix(12))"
        )
        recoveryRuntime.disconnect()
        running = false
        generation += 1
        telemetryRuntime.stopTimer()
        destroyTerminalPipeline { [weak self] _ in
            self?.stateSubject.send(.failed(.connectionFailed))
        }
    }
}
