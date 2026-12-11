import Foundation

extension IPadSourceSession {
    func sendHello(_ effect: IPadSessionEffect) throws {
        guard effect.mediaRole == UInt8(SC_SESSION_MEDIA_ROLE_HOST),
              let publicKey = artifactOwner.artifact(effect.localEnrollmentKey),
              publicKey.count == 65 else { throw IPadSessionError.malformedCoreOutput }
        var value = ScSessionHelloWireV1()
        value.kind = UInt32(SC_SESSION_HELLO_KIND_HELLO_V1)
        value.protocol_version = 2; value.auth_version = effect.authVersion
        value.record_version = 1; value.capability_version = 1
        value.capability_intent_version = 2; value.frame_meta_version = 2
        value.supported_roles = UInt32(SC_SESSION_HELLO_ROLE_SOURCE_V1)
        value.presence = UInt64(SC_SESSION_HELLO_FIELD_CAPS_V1
            | SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1)
        value.desired_role = UInt32(SC_SESSION_HELLO_ROLE_SOURCE_V1)
        value.projection = UInt32(SC_SESSION_HELLO_PROJECTION_MIRROR_V1)
        value.codecs = UInt32(SC_SESSION_HELLO_CODEC_H264_V1)
        value.caps_presence = UInt32(SC_SESSION_HELLO_CAP_MAX_WIDTH_V1
            | SC_SESSION_HELLO_CAP_MAX_HEIGHT_V1)
        value.max_width = videoConfig.width; value.max_height = videoConfig.height
        ipadResponderSetText("pad", into: &value.legacy_role)
        ipadResponderSetText(localPeerID, into: &value.peer_id)
        ipadResponderSetText("ipados", into: &value.platform)
        ipadResponderSetText(deviceName, into: &value.device_name)
        ipadResponderCopy(publicKey, into: &value.enrollment_key)
        try sendControl(IPadCoreABI.encodeSessionHello(&value))
        publish(.authenticating(peerName))
    }

    func loadCredential(_ effect: IPadSessionEffect) throws {
        guard !peerID.isEmpty else { throw IPadSessionError.malformedCoreOutput }
        let secret: Data?
        do { secret = try secureStore.pairSecret(for: peerID) }
        catch {
            try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_CREDENTIAL_LOADED)) {
                IPadCanonicalSession.setOperation(effect.operation, in: &$0)
                $0.credential_state = UInt32(SC_SESSION_CREDENTIAL_UNAVAILABLE)
            })
            return
        }
        guard secret == nil || secret?.count == Int(SC_AUTH_PAIR_SECRET_BYTES) else {
            try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_CREDENTIAL_LOADED)) {
                IPadCanonicalSession.setOperation(effect.operation, in: &$0)
                $0.credential_state = UInt32(SC_SESSION_CREDENTIAL_UNAVAILABLE)
            })
            return
        }
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_CREDENTIAL_LOADED)) { event in
            IPadCanonicalSession.setOperation(effect.operation, in: &event)
            if let secret {
                event.credential_state = UInt32(SC_SESSION_CREDENTIAL_PRESENT)
                let identifier = artifactOwner.store(secret, slot: .activeSecret)
                IPadCanonicalSession.setArtifact(
                    identifier, field: IPadCanonicalSession.Field.credential, in: &event)
            } else {
                event.credential_state = UInt32(SC_SESSION_CREDENTIAL_MISSING)
            }
        })
    }

    func createAuthProof(_ effect: IPadSessionEffect) throws {
        guard let secret = artifactOwner.artifact(effect.credential),
              let challenge = artifactOwner.artifact(effect.challenge), !peerID.isEmpty else {
            throw IPadSessionError.malformedCoreOutput
        }
        var proof = try IPadCanonicalAuth.createProof(
            secret: secret, nonce: challenge, prover: localPeerID, verifier: peerID)
        defer { ipadZeroize(&proof) }
        var initiatorChallenge = try IPadCanonicalAuth.randomBytes(count: 32)
        defer { ipadZeroize(&initiatorChallenge) }
        let proofID = artifactOwner.store(proof)
        let challengeID = artifactOwner.store(initiatorChallenge, slot: .initiatorChallenge)
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_AUTH_PROOF_CREATED)) { event in
            IPadCanonicalSession.setOperation(effect.operation, in: &event)
            IPadCanonicalSession.setArtifact(
                proofID, field: IPadCanonicalSession.Field.proof, in: &event)
            IPadCanonicalSession.setArtifact(
                challengeID, field: IPadCanonicalSession.Field.localChallenge, in: &event)
        })
    }

    func sendAuth(_ effect: IPadSessionEffect) throws {
        guard let proof = artifactOwner.artifact(effect.proof),
              let challenge = artifactOwner.artifact(effect.challenge) else {
            throw IPadSessionError.malformedCoreOutput
        }
        try sendControl(IPadCanonicalAuth.encode(.auth(proof: proof, challenge: challenge)))
    }

    func verifyMutualProof(_ effect: IPadSessionEffect) throws {
        guard let secret = artifactOwner.artifact(effect.credential),
              let challenge = artifactOwner.artifact(effect.challenge),
              let proof = artifactOwner.artifact(effect.proof), !peerID.isEmpty else {
            throw IPadSessionError.malformedCoreOutput
        }
        let valid = try IPadCanonicalAuth.verifyProof(
            proof, secret: secret, nonce: challenge, prover: peerID, verifier: localPeerID)
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0)
            $0.valid = valid ? 1 : 0
        })
    }

    func writeCredential(_ effect: IPadSessionEffect) {
        var success = false
        if let secret = artifactOwner.artifact(effect.credential), !peerID.isEmpty {
            do {
                try secureStore.storePairSecretIfAbsent(secret, for: peerID)
                success = true
            } catch { success = false }
        }
        drive(UInt32(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0)
            $0.success = success ? 1 : 0
        }
    }

    func beginCapabilities(_ effect: IPadSessionEffect) throws {
        guard capability == nil, intentCapability == nil, capabilityOperation == 0,
              effect.operation != 0 else {
            throw IPadSessionError.malformedCoreOutput
        }
        capabilityOperation = effect.operation
        let operation = effect.operation
        let send: (Data, @escaping @Sendable (Bool) -> Void) throws -> Void = {
            [weak self] payload, completion in
            guard let self else { completion(false); return }
            guard self.capabilityOperation == operation else { completion(false); return }
            try self.sendControl(payload, capabilityOperation: operation, completion: completion)
        }
        let complete: (Bool) -> Void = { [weak self] success in
            self?.withLock { self?.completeCapabilities(operation: operation, success: success) }
        }
        publish(.negotiating(peerName))
        if peerCapabilityIntentVersion == UInt16(SC_CAPABILITY_INTENT_API_VERSION_V2) {
            let owner = IPadCanonicalCapabilityIntent(
                send: send, complete: complete, mode: .sourceOfferer)
            intentCapability = owner
            do { try owner.start(generation: sessionGeneration) }
            catch {
                intentCapability?.close(); intentCapability = nil; capabilityOperation = 0
                throw error
            }
        } else {
            let owner = IPadCanonicalCapability(
                send: send, complete: complete, mode: .sourceOfferer)
            capability = owner
            do { try owner.start(generation: sessionGeneration) }
            catch {
                capability?.close(); capability = nil; capabilityOperation = 0
                throw error
            }
        }
    }

    func completeCapabilities(operation: UInt64, success: Bool) {
        guard !terminal, capabilityOperation == operation else { return }
        capabilityOperation = 0
        capability?.close(); capability = nil
        intentCapability?.close(); intentCapability = nil
        guard success else { return fail("capability write failed") }
        drive(UInt32(SC_SESSION_EVENT_CAPABILITIES_COMMITTED)) {
            IPadCanonicalSession.setOperation(operation, in: &$0)
            $0.success = 1
        }
    }

    func notifyReady() throws {
        let snapshot = try reducer.snapshot()
        guard snapshot.records_active == 1,
              snapshot.session_phase == UInt32(SC_SESSION_PHASE_READY),
              snapshot.invariants_hold == 1 else { throw IPadSessionError.malformedCoreOutput }
        guard !videoConfigurationReady, videoConfigWrite == nil else {
            throw IPadSessionError.malformedCoreOutput
        }
        ready = true; publish(.ready(peerName))
        try sendControl(IPadCoreABI.encodeVideoConfig(videoConfig), register: { value in
            self.videoConfigWrite = value
        }, completionWithIdentity: { [weak self] identity, success in
            self?.withLock {
                guard let self, !self.terminal, self.videoConfigWrite == identity else { return }
                self.videoConfigWrite = nil
                guard success else {
                    self.fail("video configuration send failed")
                    return
                }
                self.videoConfigurationReady = true
                self.onMediaReady?()
            }
        })
    }

    func sendControl(
        _ payload: Data,
        capabilityOperation: UInt64? = nil,
        register: ((WriteIdentity) -> Void)? = nil,
        completion: (@Sendable (Bool) -> Void)? = nil,
        completionWithIdentity: (@Sendable (WriteIdentity, Bool) -> Void)? = nil
    ) throws {
        guard !terminal else { throw IPadSessionError.invalidConfiguration }
        let frame = try reducer.sealFrame(channel: 0, flags: 0, payload: payload)
        let ingressCompletion = try ingress.holdCompletion()
        let identity = try allocateWrite()
        register?(identity)
        transport.send(frame) { [weak self] success in
            self?.withLock {
                guard let self, !self.terminal, identity.generation == self.sessionGeneration else {
                    return
                }
                if let capabilityOperation,
                   self.capabilityOperation != capabilityOperation { return }
                if let completionWithIdentity { completionWithIdentity(identity, success) }
                else if let completion { completion(success) }
                else if !success { self.fail("control send failed") }
                self.completeIngress(ingressCompletion)
            }
        }
    }

    func completeIngress(_ completion: IPadStagedIngressCompletion?) {
        guard let completion, !terminal else { return }
        do {
            try ingress.complete(completion, push: pushIngress, route: { try route(&$0) })
            drainQueuedInbound()
        } catch {
            failureMessage = "inbound completion: \(error)"
            rejectInbound()
        }
    }

    func pushIngress(_ input: Data?) throws -> IPadSecureInboundFrame? {
        if let input { return try reducer.push(input) }
        return try reducer.advanceBufferedInbound()
    }

    func rejectInbound() {
        guard !terminal else { return }
        do { try execute(reducer.takeEffects()) }
        catch { settle(.failed(failureMessage ?? "inbound frame rejected")); transport.cancel() }
        if !terminal { fail(failureMessage ?? "authenticated frame rejected") }
    }
}
