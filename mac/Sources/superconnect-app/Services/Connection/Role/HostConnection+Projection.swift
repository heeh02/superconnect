import Foundation
import SuperconnectCore

extension HostConnection {
    func setProjectionIntent(_ intent: ProjectionIntent) {
        _ = requestProjectionIntent(intent)
    }

    @discardableResult
    func requestProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        issueProjectionIntent(intent, forceNewSession: false)
    }

    @discardableResult
    func refreshProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        issueProjectionIntent(intent, forceNewSession: true)
    }

    private func issueProjectionIntent(
        _ intent: ProjectionIntent,
        forceNewSession: Bool
    ) -> UInt64 {
        projectionRevisionLock.lock()
        lastIssuedProjectionRevision &+= 1
        if lastIssuedProjectionRevision == 0 { lastIssuedProjectionRevision = 1 }
        let revision = lastIssuedProjectionRevision
        projectionRevisionLock.unlock()
        lifeQ.async {
            let previousMode = self.projectionIntent.mode
            self.projectionRequestRevision = revision
            guard forceNewSession || self.projectionIntent != intent else { return }
            if self.running, previousMode == .primary, intent.mode != .primary {
                self.primaryDisplayEnabled = false
                self.sourcePipeline.setPrimaryDisplay(false)
                guard !self.sourcePipeline.hasPendingPrimaryDisplayRestore else { return }
            }
            self.projectionIntent = intent
            self.lowLatencyEnabled = intent.transportProfile == .udpV2
            if self.running, forceNewSession || previousMode != intent.mode {
                self.retry(generation: self.generation)
            }
        }
        return revision
    }

    func setPrimaryDisplay(_ enabled: Bool) {
        setPrimaryDisplay(enabled, requiring: nil)
    }

    func setPrimaryDisplay(
        _ enabled: Bool,
        requiring commit: ProjectionSessionCommit?
    ) {
        lifeQ.async {
            if enabled, let commit,
               (!self.running || self.generation != commit.sessionGeneration
                || self.currentProjectionSessionCommit != commit) {
                self.primaryDisplaySubject.send(.waitingForDisplay)
                return
            }
            if enabled, let commit {
                let applied = self.displayGraph.withQuiescentGraph(
                    expectedEpoch: commit.displayGraphEpoch
                ) {
                    self.primaryDisplayEnabled = true
                    self.sourcePipeline.setPrimaryDisplay(true)
                }
                if !applied { self.primaryDisplaySubject.send(.waitingForDisplay) }
            } else if enabled {
                // Unfenced compatibility calls may express intent but never mutate an existing
                // topology. Production promotion always carries a full session+graph commit.
                self.primaryDisplayEnabled = false
                self.primaryDisplaySubject.send(.waitingForDisplay)
            } else {
                self.primaryDisplayEnabled = false
                self.sourcePipeline.setPrimaryDisplay(false)
            }
        }
    }

    func validateProjectionCommit(
        _ commit: ProjectionSessionCommit,
        completion: @escaping (ProjectionCommitValidation) -> Void
    ) {
        lifeQ.async {
            let isCurrent = self.running
                && self.sessionRuntime.handshaked
                && self.generation == commit.sessionGeneration
                && self.currentProjectionSessionCommit == commit
            completion(isCurrent ? .current : .stale)
        }
    }
}
