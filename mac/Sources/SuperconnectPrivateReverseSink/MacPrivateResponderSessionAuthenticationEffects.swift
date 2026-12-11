import Foundation
import SuperconnectCore

extension MacPrivateResponderSessionDriver {
    func executeLoadCredential(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              register(context, kind: .loadCredential) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        credentialStore.load(context: context, peer: peer.rawValue) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .loadCredential) else { return }
                let state: PortableSessionCredentialState
                switch result {
                case .success(.missing):
                    self.cachedCredentialPeer = nil
                    state = .missing
                case .success(.unavailable), .failure:
                    self.cachedCredentialPeer = nil
                    state = .unavailable
                case .success(.present(let bytes)):
                    guard let credential = self.storeArtifact(bytes) else {
                        self.drive(.transportFailed)
                        return
                    }
                    self.cachedCredentialPeer = self.peerIdentity
                    state = .present(credential)
                }
                self.drive(.credentialLoaded(
                    operation: completion.context.operation,
                    state: state
                ))
            }
        }
    }

    func executeEnrollmentApproval(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              let peerKey = data(effect.peerEnrollmentKey),
              register(context, kind: .enrollmentApproval) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        approval.requestApproval(
            context: context,
            peer: peer.rawValue,
            peerEnrollmentPublicKey: peerKey
        ) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .enrollmentApproval) else { return }
                let approved: Bool
                switch result {
                case .success(let value): approved = value
                case .failure: approved = false
                }
                self.drive(.enrollmentApproved(
                    operation: completion.context.operation,
                    approved: approved
                ))
            }
        }
    }

    func executePrepareEnrollment(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              effect.localEnrollmentKey == configuration.localEnrollmentKey,
              let peerKey = data(effect.peerEnrollmentKey),
              register(context, kind: .prepareEnrollment) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let request = MacPrivateResponderEnrollmentRequest(
            context: context,
            localIdentity: configuration.localIdentity.rawValue,
            peerIdentity: peer.rawValue,
            peerEnrollmentPublicKey: peerKey
        )
        cryptography.prepareEnrollment(request) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .prepareEnrollment) else { return }
                guard case .success(let material) = result,
                      let credential = self.storeArtifact(material.candidateCredential),
                      let challenge = self.storeArtifact(material.challenge),
                      let envelope = self.storePairSecretEnvelope(material.envelope) else {
                    self.drive(.transportFailed)
                    return
                }
                self.responderChallengeArtifact = challenge
                self.replaceArtifact(
                    self.configuration.localEnrollmentKey,
                    with: material.localEnrollmentPublicKey
                )
                self.drive(.enrollmentPrepared(
                    operation: completion.context.operation,
                    candidateCredential: credential,
                    challenge: challenge,
                    envelope: envelope
                ))
            }
        }
    }

    func executeGenerateChallenge(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect),
              register(context, kind: .generateChallenge) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        cryptography.generateChallenge(context: context) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .generateChallenge) else { return }
                guard case .success(let bytes) = result,
                      let challenge = self.storeArtifact(bytes) else {
                    self.drive(.transportFailed)
                    return
                }
                self.responderChallengeArtifact = challenge
                self.drive(.challengeGenerated(
                    operation: completion.context.operation,
                    challenge: challenge
                ))
            }
        }
    }

    func executeVerifyPeerProof(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peerIdentity,
              let credential = data(effect.credential),
              let challenge = data(effect.challenge),
              let proof = data(effect.proof),
              register(context, kind: .verifyPeerProof) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let request = MacPrivateResponderPeerProofRequest(
            context: context,
            localIdentity: configuration.localIdentity.rawValue,
            peerIdentity: peer.rawValue,
            credential: credential,
            challenge: challenge,
            proof: proof
        )
        cryptography.verifyPeerProof(request) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .verifyPeerProof) else { return }
                let valid: Bool
                switch result {
                case .success(let value): valid = value
                case .failure: valid = false
                }
                self.drive(.peerProofVerified(
                    operation: completion.context.operation,
                    valid: valid
                ))
            }
        }
    }

    func executeCreateMutualProof(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peerIdentity,
              var credential = data(effect.credential),
              var peerChallenge = data(effect.challenge),
              let responderChallengeID = responderChallengeArtifact,
              var responderChallenge = data(responderChallengeID),
              register(context, kind: .createMutualProof) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        defer {
            credential.resetBytes(in: credential.indices)
            peerChallenge.resetBytes(in: peerChallenge.indices)
            responderChallenge.resetBytes(in: responderChallenge.indices)
        }
        guard setPendingRecordMaterial(
            secret: credential,
            responderChallenge: responderChallenge,
            initiatorChallenge: peerChallenge
        ) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        let request = MacPrivateResponderMutualProofRequest(
            context: context,
            localIdentity: configuration.localIdentity.rawValue,
            peerIdentity: peer.rawValue,
            credential: credential,
            peerChallenge: peerChallenge
        )
        cryptography.createMutualProof(request) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .createMutualProof) else { return }
                guard case .success(let bytes) = result,
                      let proof = self.storeArtifact(bytes) else {
                    self.drive(.transportFailed)
                    return
                }
                self.drive(.mutualProofCreated(
                    operation: completion.context.operation,
                    proof: proof
                ))
            }
        }
    }

    func executeWriteCredential(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect), let peer = peer(effect),
              let credential = data(effect.credential),
              register(context, kind: .writeCredential) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        credentialStore.write(
            context: context,
            peer: peer.rawValue,
            credential: credential
        ) { [weak self] completion in
            self?.withLock {
                guard let self,
                      let result = self.consume(completion, kind: .writeCredential) else { return }
                let success: Bool
                if case .success = result { success = true } else { success = false }
                self.drive(.credentialWriteCompleted(
                    operation: completion.context.operation,
                    success: success
                ))
            }
        }
    }

    func executeCancelCredentialWrite(_ effect: PortableSessionEffect) throws {
        guard let context = context(effect) else {
            throw MacPrivateResponderSessionDriverError.malformedCoreEffect
        }
        if pending[context.operation] == .writeCredential {
            pending[context.operation] = nil
        }
        credentialStore.cancelWrite(context: context)
    }
}
