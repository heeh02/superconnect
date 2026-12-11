import Foundation

/// Tracks one peer-authored recovery anchor through actual native decoder stages.
/// The receiver does not instantiate ScMediaRecovery or emit source-local completion.
final class IPadReceiverMediaRecoveryState: @unchecked Sendable {
    private enum Stage: Equatable {
        case awaitingAcceptance
        case acceptanceWriting
        case awaitingOutput
    }

    private var identity: IPadMediaRecoveryIdentity?
    private var stage: Stage = .awaitingAcceptance
    private var outputObserved = false

    func receiveAnchor(_ value: IPadMediaRecoveryIdentity) -> Bool {
        guard value.generation != 0, value.recoveryID != 0, value.sourceFrameID != 0 else {
            return false
        }
        if identity == value { return true }
        if let current = identity {
            guard current.generation == value.generation,
                  current.recoveryID == value.recoveryID,
                  value.sourceFrameID > current.sourceFrameID else { return false }
        }
        identity = value
        stage = .awaitingAcceptance
        outputObserved = false
        return true
    }

    func decoderAccepted(
        streamEpoch: UInt64,
        sourceFrameID: UInt64,
        keyframe: Bool
    ) -> IPadMediaRecoveryIdentity? {
        guard keyframe,
              matches(streamEpoch: streamEpoch, sourceFrameID: sourceFrameID),
              stage == .awaitingAcceptance,
              let identity else { return nil }
        stage = .acceptanceWriting
        return identity
    }

    func decoderOutput(
        streamEpoch: UInt64,
        sourceFrameID: UInt64,
        keyframe: Bool
    ) -> IPadMediaRecoveryIdentity? {
        guard keyframe,
              matches(streamEpoch: streamEpoch, sourceFrameID: sourceFrameID),
              let identity else { return nil }
        switch stage {
        case .acceptanceWriting:
            outputObserved = true
            return nil
        case .awaitingOutput:
            clear()
            return identity
        case .awaitingAcceptance:
            return nil
        }
    }

    func acceptanceWritten(_ value: IPadMediaRecoveryIdentity) -> IPadMediaRecoveryIdentity? {
        guard identity == value, stage == .acceptanceWriting else { return nil }
        if outputObserved {
            clear()
            return value
        }
        stage = .awaitingOutput
        return nil
    }

    func clear() {
        identity = nil
        stage = .awaitingAcceptance
        outputObserved = false
    }

    private func matches(streamEpoch: UInt64, sourceFrameID: UInt64) -> Bool {
        guard let identity else { return false }
        return identity.generation == streamEpoch
            && identity.sourceFrameID == sourceFrameID
    }
}

extension IPadResponderSession {
    public func sendReceiverProgress(_ snapshot: IPadReceiverProgressSnapshot) throws {
        try withLock {
            guard ready, !terminal, let generation = UInt32(exactly: sessionGeneration) else {
                throw IPadCoreError.malformedFrame
            }
            try sendControl(IPadCoreABI.encodeReceiverProgress(
                snapshot,
                sessionGeneration: generation,
                decoderGeneration: sessionGeneration
            ))
        }
    }

    func receiveRecoveryAnchor(_ payload: Data) throws {
        guard ready else { throw IPadCoreError.malformedFrame }
        let identity = try IPadMediaRecoveryWire.decode(payload, expected: .anchor)
        _ = mediaRecoveryState.receiveAnchor(identity)
    }

    func receiverDecoderAccepted(
        streamEpoch: UInt64,
        sourceFrameID: UInt64,
        keyframe: Bool
    ) {
        mediaRecoveryQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard !self.terminal,
                      let identity = self.mediaRecoveryState.decoderAccepted(
                          streamEpoch: streamEpoch,
                          sourceFrameID: sourceFrameID,
                          keyframe: keyframe
                      ) else { return }
                self.sendRecoveryFeedback(.accepted, identity: identity)
            }
        }
    }

    func receiverDecoderOutput(
        streamEpoch: UInt64,
        sourceFrameID: UInt64,
        keyframe: Bool
    ) {
        mediaRecoveryQueue.async { [weak self] in
            guard let self else { return }
            self.withLock {
                guard !self.terminal,
                      let identity = self.mediaRecoveryState.decoderOutput(
                          streamEpoch: streamEpoch,
                          sourceFrameID: sourceFrameID,
                          keyframe: keyframe
                      ) else { return }
                self.sendRecoveryFeedback(.output, identity: identity)
            }
        }
    }

    private func sendRecoveryFeedback(
        _ type: IPadMediaRecoveryWireType,
        identity: IPadMediaRecoveryIdentity
    ) {
        do {
            try sendControl(IPadMediaRecoveryWire.encode(type, identity: identity)) {
                [weak self] success in
                guard let self else { return }
                self.mediaRecoveryQueue.async {
                    self.withLock {
                        guard !self.terminal else { return }
                        guard success else {
                            self.fail("receiver recovery feedback failed")
                            return
                        }
                        if type == .accepted,
                           let output = self.mediaRecoveryState.acceptanceWritten(identity) {
                            self.sendRecoveryFeedback(.output, identity: output)
                        }
                    }
                }
            }
        } catch {
            fail("receiver recovery feedback failed")
        }
    }
}
