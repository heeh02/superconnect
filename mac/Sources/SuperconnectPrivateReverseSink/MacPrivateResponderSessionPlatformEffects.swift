import Foundation
import SuperconnectCore

extension MacPrivateResponderSessionDriver {
    func executeOpenTransport(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), register(context, kind: .openTransport) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        transport.open(context: context) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .openTransport) else { return }
                switch result {
                case .success:
                    self.drive(.transportOpened(operation: completion.context.operation))
                case .failure:
                    self.drive(.transportFailed)
                }
            }
        }
    }

    func executeSendHelloAck(_ effect: PortableSessionEffect) throws {
        guard let generation = effect.generation,
              generation == configuration.generation,
              let identity = effect.identity,
              let mediaRole = effect.mediaRole,
              let sendID = beginSend() else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let challenge = effect.challenge.flatMap { data($0) }
        let localKey = effect.localEnrollmentKey.flatMap { data($0) }
        if effect.challenge != nil, challenge == nil {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        if effect.localEnrollmentKey != nil, localKey == nil {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let message = MacPrivateResponderHelloAck(
            generation: generation,
            identity: identity.rawValue,
            mediaRole: mediaRole,
            frameMetaVersion: VideoFrameMeta.latestVersion,
            authVersion: effect.authVersion,
            challenge: challenge,
            enrollment: effect.enrollment,
            localEnrollmentPublicKey: localKey
        )
        transport.sendHelloAck(message) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consumeSend(sendID, completion: completion) else { return }
                if case .failure = result { self.drive(.transportFailed) }
                self.flushIngressReadyWaiters()
            }
        }
    }

    func executeSendEnrollment(_ effect: PortableSessionEffect) throws {
        guard let envelope = pairSecretEnvelope(effect.envelope), let sendID = beginSend() else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        transport.sendEnrollment(
            envelope: envelope,
            generation: configuration.generation
        ) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consumeSend(sendID, completion: completion) else { return }
                if case .failure = result { self.drive(.transportFailed) }
                self.flushIngressReadyWaiters()
            }
        }
    }

    func executeClaimAdmission(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              register(context, kind: .claimAdmission) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        admission.claim(context: context, peer: peer.rawValue) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .claimAdmission) else { return }
                switch result {
                case .success(let claim):
                    self.drive(.admissionClaimSucceeded(
                        operation: completion.context.operation,
                        claim: claim
                    ))
                case .failure:
                    self.drive(.admissionClaimFailed(operation: completion.context.operation))
                }
            }
        }
    }

    func executeFinalAuthAck(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let proof = data(effect.proof),
              register(context, kind: .finalAuthAck) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let message = MacPrivateResponderFinalAuthAck(context: context, proof: proof)
        transport.submitFinalAuthAck(message) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .finalAuthAck) else { return }
                self.drive(.finalAckSubmitted(
                    operation: completion.context.operation,
                    success: result.isSuccess
                ))
            }
        }
    }

    func executeFinalHelloAck(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let generation = effect.generation,
              generation == configuration.generation,
              let identity = effect.identity, let role = effect.mediaRole,
              register(context, kind: .finalHelloAck) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let message = MacPrivateResponderFinalHelloAck(
            context: context,
            identity: identity.rawValue,
            mediaRole: role,
            frameMetaVersion: VideoFrameMeta.latestVersion
        )
        transport.submitFinalHelloAck(message) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .finalHelloAck) else { return }
                self.drive(.finalAckSubmitted(
                    operation: completion.context.operation,
                    success: result.isSuccess
                ))
            }
        }
    }

    func executeCommitCapabilities(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              let role = effect.mediaRole,
              register(context, kind: .commitCapabilities) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let request = MacPrivateResponderCapabilityRequest(
            context: context,
            peerIdentity: peer.rawValue,
            mediaRole: role
        )
        capability.commit(request) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .commitCapabilities) else { return }
                if result.isSuccess {
                    self.observer.capabilitiesCommitted(generation: self.configuration.generation)
                }
                self.drive(.capabilitiesCommitted(
                    operation: completion.context.operation,
                    success: result.isSuccess
                ))
            }
        }
    }
}

private extension Result {
    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}
