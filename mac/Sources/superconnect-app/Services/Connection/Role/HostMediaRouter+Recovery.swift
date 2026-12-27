import Foundation
import SuperconnectCore
import SuperconnectProducer

struct PendingRecoveryAnchor {
    let accessUnit: EncodedAccessUnit
    let metadata: Data
    let context: HostMediaSessionContext
    let writer: ReliableVideoFrameWriter
    let optionalSender: OptionalVideoSender
    let producer: Producer
    let ticket: PortableMediaTicket?
}

extension HostMediaRouter {
    func configureMediaRecovery() {
        mediaRecovery.configure(.init(
            pauseAuxiliary: { [weak self] generation, recoveryID in
                guard let self, generation == self.streamEpoch else { return }
                self.activation = .arming
                self.setRecoveryRoute(active: false, pending: true)
                self.optionalVideoSender?.setPaused(true)
                self.hooks?.diag("recovery \(recoveryID) paused auxiliary generation=\(generation)")
            },
            requestReliableAnchor: { [weak self] generation, recoveryID, attempt in
                guard let self, generation == self.streamEpoch else { return }
                if self.pendingRecoveryAnchor == nil { self.producer?.forceKeyframe() }
                self.hooks?.diag("recovery \(recoveryID) request reliable anchor attempt=\(attempt)")
            },
            submitReliableAnchor: { [weak self] identity in
                self?.submitRecoveryAnchor(identity)
            },
            armTimeout: { [weak self] generation, recoveryID, timerID, attempt in
                self?.armRecoveryTimeout(
                    generation: generation, recoveryID: recoveryID,
                    timerID: timerID, attempt: attempt)
            },
            cancelTimeout: { [weak self] timerID in self?.cancelRecoveryTimeout(timerID) },
            resumeAuxiliary: { [weak self] identity in self?.resumeAuxiliary(identity) },
            fallbackReliable: { [weak self] reason in
                self?.downgradeToReliable(reason: "anchor recovery fallback \(reason)")
            },
            recovered: { [weak self] identity in
                self?.hooks?.diag("recovery \(identity.recoveryID) output barrier complete source=\(identity.sourceFrameID)")
            },
            failedClosed: { [weak self] message in
                self?.hooks?.diag(message)
                self?.downgradeToReliable(reason: "media recovery failed closed")
            }
        ))
    }

    func beginMediaRecovery(generation: UInt64) -> Bool {
        endMediaRecovery()
        return mediaRecovery.begin(generation: generation)
    }

    func endMediaRecovery() {
        for item in recoveryTimers.values { item.cancel() }
        recoveryTimers.removeAll()
        if let pendingRecoveryAnchor, let ticket = pendingRecoveryAnchor.ticket {
            _ = mediaLedger.settle(ticket, as: .dropped(.reconfigured))
        }
        pendingRecoveryAnchor = nil
        mediaRecovery.end()
    }

    func startMediaRecovery(reason: String) {
        guard optionalVideoSender != nil else { return }
        guard let snapshot = mediaRecovery.snapshot(), snapshot.generation == streamEpoch else {
            downgradeToReliable(reason: "missing recovery generation")
            return
        }
        if snapshot.auxiliaryActive {
            hooks?.diag("media recovery start reason=\(reason)")
            mediaRecovery.lossDetected(generation: snapshot.generation)
        }
    }

    func acceptRecoveryAnchor(_ pending: PendingRecoveryAnchor, generation: UInt64) {
        guard generation == streamEpoch,
              isCurrentProducer(ObjectIdentifier(pending.producer)),
              hooks?.isCurrentGeneration(pending.context.generation) == true else {
            if let ticket = pending.ticket { _ = mediaLedger.settle(ticket, as: .dropped(.staleProducer)) }
            return
        }
        if let previous = pendingRecoveryAnchor, let ticket = previous.ticket {
            _ = mediaLedger.settle(ticket, as: .dropped(.superseded))
        }
        pendingRecoveryAnchor = pending
        guard let snapshot = mediaRecovery.snapshot() else {
            downgradeToReliable(reason: "recovery snapshot unavailable")
            return
        }
        if snapshot.auxiliaryActive { mediaRecovery.lossDetected(generation: generation) }
        guard let recoveryID = mediaRecovery.snapshot()?.recoveryID else {
            if let ticket = pending.ticket { _ = mediaLedger.settle(ticket, as: .dropped(.policy)) }
            pendingRecoveryAnchor = nil
            return
        }
        let source = UInt64(UInt32(truncatingIfNeeded: pending.accessUnit.token.sourceFrameID))
        guard source != 0 else {
            if let ticket = pending.ticket { _ = mediaLedger.settle(ticket, as: .dropped(.invalidAccessUnit)) }
            pendingRecoveryAnchor = nil
            return
        }
        mediaRecovery.anchorPrepared(PortableRecoveryIdentity(
            generation: generation, recoveryID: recoveryID, sourceFrameID: source))
    }

    func handleRecoveryAccepted(_ control: MediaRecoveryControl) {
        mediaRecovery.receiverAccepted(control.identity)
    }

    func handleRecoveryOutput(_ control: MediaRecoveryControl) {
        mediaRecovery.receiverOutput(control.identity)
    }

    private func submitRecoveryAnchor(_ identity: PortableRecoveryIdentity) {
        guard identity.generation == streamEpoch, let pending = pendingRecoveryAnchor,
              UInt64(UInt32(truncatingIfNeeded: pending.accessUnit.token.sourceFrameID)) == identity.sourceFrameID,
              isCurrentProducer(ObjectIdentifier(pending.producer)) else {
            mediaRecovery.routeUnavailable(generation: identity.generation)
            return
        }
        pendingRecoveryAnchor = nil
        pending.optionalSender.beginGop { [weak self] gopEpoch, firstFrameSequence in
            self?.lifeQ.async {
                guard let self,
                      self.isCurrentProducer(ObjectIdentifier(pending.producer)),
                      self.hooks?.isCurrentGeneration(pending.context.generation) == true,
                      self.streamEpoch == identity.generation,
                      let live = self.mediaRecovery.snapshot(),
                      live.generation == identity.generation,
                      live.recoveryID == identity.recoveryID,
                      live.sourceFrameID == identity.sourceFrameID else {
                    if let ticket = pending.ticket {
                        _ = self?.mediaLedger.settle(ticket, as: .dropped(.staleProducer))
                    }
                    return
                }
                // Keep only the identity while beginGop is pending. A stale GOP must never
                // allocate a CONTROL record, and video_epoch must precede recovery_anchor.
                let connectionGeneration = pending.context.generation
                let ticket = pending.ticket
                pending.writer.write(
                    pending.accessUnit, metadata: pending.metadata,
                    recovery: ReliableVideoRecovery(
                        identity: identity, epoch: gopEpoch, firstFrameSequence: firstFrameSequence)
                ) { [weak self, weak producer = pending.producer] outcome in
                    self?.lifeQ.async {
                        guard let self else { return }
                        let current = self.streamEpoch == identity.generation
                            && self.hooks?.isCurrentGeneration(connectionGeneration) == true
                            && producer.map { self.isCurrentProducer(ObjectIdentifier($0)) } == true
                        if let ticket {
                            _ = self.mediaLedger.settleReliable(
                                ticket, completion: current ? .current(outcome) : .stale)
                        }
                        guard current else { return }
                        if outcome == .submitted {
                            self.mediaRecovery.localSubmitted(identity)
                            producer?.kick()
                        } else {
                            self.mediaRecovery.routeUnavailable(generation: identity.generation)
                        }
                    }
                }
            }
        }
    }

    private func armRecoveryTimeout(
        generation: UInt64, recoveryID: UInt64, timerID: UInt64, attempt: UInt32
    ) {
        cancelRecoveryTimeout(timerID)
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.recoveryTimers.removeValue(forKey: timerID)
            self.hooks?.diag("recovery \(recoveryID) timeout attempt=\(attempt)")
            self.mediaRecovery.timeout(
                generation: generation, recoveryID: recoveryID, timerID: timerID)
        }
        recoveryTimers[timerID] = item
        lifeQ.asyncAfter(deadline: .now() + .milliseconds(900), execute: item)
    }

    private func cancelRecoveryTimeout(_ timerID: UInt64) {
        recoveryTimers.removeValue(forKey: timerID)?.cancel()
    }

    private func resumeAuxiliary(_ identity: PortableRecoveryIdentity) {
        guard identity.generation == streamEpoch,
              mediaRecovery.snapshot()?.auxiliaryActive == true,
              optionalVideoSender != nil else { return }
        activation = .active
        setRecoveryRoute(active: true, pending: false)
        optionalVideoSender?.activatePendingGop()
        hooks?.diag("receiver OUTPUT anchor recovery=\(identity.recoveryID) source=\(identity.sourceFrameID); auxiliary resumed")
    }
}
