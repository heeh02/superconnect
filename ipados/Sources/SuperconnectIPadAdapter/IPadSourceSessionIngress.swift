import Foundation

extension IPadSourceSession {
    func transportState(_ value: IPadTransportState) {
        withLock {
            guard !terminal else { return }
            switch value {
            case .ready:
                guard openOperation != 0 else { return fail("transport operation missing") }
                let operation = openOperation
                openOperation = 0
                drive(UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
                    IPadCanonicalSession.setOperation(operation, in: &$0)
                }
            case .failed(let reason):
                terminalConnectionFailure = .networkDown
                fail("network: \(reason)")
            case .cancelled:
                drive(UInt32(SC_SESSION_EVENT_TRANSPORT_CLOSED))
            case .other: break
            }
        }
    }

    func receive(_ bytes: Data) {
        withLock {
            guard !terminal, !bytes.isEmpty else { return }
            guard ingress.acceptsInput else {
                queueInbound(bytes)
                return
            }
            do {
                try ingress.begin(bytes, push: pushIngress, route: { try route(&$0) })
            } catch IPadStagedIngressError.invalidState {
                fail("staged ingress accepted an invalid concurrent begin")
            } catch {
                failureMessage = "inbound route: \(error)"
                rejectInbound()
            }
        }
    }

    func drainQueuedInbound() {
        while !terminal, !pendingInbound.isEmpty {
            guard ingress.acceptsInput else { return }
            let bytes = pendingInbound.removeFirst()
            pendingInboundBytes -= bytes.count
            do {
                try ingress.begin(bytes, push: pushIngress, route: { try route(&$0) })
            } catch IPadStagedIngressError.invalidState {
                fail("staged ingress accepted an invalid queued begin")
                return
            } catch {
                failureMessage = "queued inbound route: \(error)"
                rejectInbound()
                return
            }
        }
    }

    private func queueInbound(_ bytes: Data) {
        guard pendingInboundBytes + bytes.count <= 256 * 1024 else {
            fail("inbound backlog exceeded")
            return
        }
        pendingInbound.append(bytes)
        pendingInboundBytes += bytes.count
    }

    func route(_ frame: inout IPadSecureInboundFrame) throws {
        guard frame.channel == 0, let envelope = frame.control else {
            throw IPadCoreError.malformedFrame
        }
        try control(frame.payload, kind: envelope.kind)
    }

    private func control(_ payload: Data, kind: UInt32) throws {
        switch kind {
        case UInt32(SC_CONTROL_KIND_HELLO_ACK_V1):
            try receiveHelloAck(payload)
        case UInt32(SC_CONTROL_KIND_AUTH_ACK_V1):
            guard !peerID.isEmpty else { throw IPadCoreError.malformedFrame }
            guard case .authAck(let proof) = try IPadCanonicalAuth.decode(payload) else {
                throw IPadCoreError.malformedFrame
            }
            let proofID = artifactOwner.store(proof)
            try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_PEER_AUTH_ACK)) { event in
                IPadCanonicalSession.setArtifact(
                    proofID, field: IPadCanonicalSession.Field.proof, in: &event)
            })
        case UInt32(SC_CONTROL_KIND_PAIR_SECRET_V1):
            try receivePairSecret(payload)
        case UInt32(SC_CONTROL_KIND_CAPABILITY_V1):
            guard capabilityOperation != 0, let capability else {
                throw IPadCoreError.malformedFrame
            }
            try capability.receive(payload)
        case UInt32(SC_CONTROL_KIND_CAPABILITY_INTENT_PROFILE_V2_V1):
            guard capabilityOperation != 0, let capability = intentCapability else {
                throw IPadCoreError.malformedFrame
            }
            try capability.receiveProfile(payload)
        case UInt32(SC_CONTROL_KIND_CAPABILITY_INTENT_V2_V1):
            guard capabilityOperation != 0, let capability = intentCapability else {
                throw IPadCoreError.malformedFrame
            }
            try capability.receive(payload)
        case UInt32(SC_CONTROL_KIND_REQUEST_KEYFRAME_V1):
            guard ready else { throw IPadCoreError.malformedFrame }
            try beginMediaRecovery(reason: IPadMediaRecoveryWire.decodeKeyframeRequest(payload))
        case UInt32(SC_CONTROL_KIND_ANCHOR_ACCEPTED_V1):
            try receiveMediaRecovery(payload, type: .accepted)
        case UInt32(SC_CONTROL_KIND_ANCHOR_OUTPUT_V1):
            try receiveMediaRecovery(payload, type: .output)
        case UInt32(SC_CONTROL_KIND_PING_V1), UInt32(SC_CONTROL_KIND_PONG_V1),
             UInt32(SC_CONTROL_KIND_BYE_V1):
            guard ready else { throw IPadCoreError.malformedFrame }
            let value = try IPadCoreABI.decodeSessionControl(payload)
            switch value.kind {
            case UInt32(SC_SESSION_CONTROL_KIND_PING_V1):
                var pong = ScSessionControlWireV1()
                pong.kind = UInt32(SC_SESSION_CONTROL_KIND_PONG_V1)
                pong.presence = value.presence | UInt32(SC_SESSION_CONTROL_FIELD_T1_V1)
                pong.sequence = value.sequence; pong.t0 = value.t0
                pong.t1 = UInt64(DispatchTime.now().uptimeNanoseconds / 1_000)
                try sendControl(IPadCoreABI.encodeSessionControl(&pong))
            case UInt32(SC_SESSION_CONTROL_KIND_BYE_V1): close()
            case UInt32(SC_SESSION_CONTROL_KIND_PONG_V1): break
            default: throw IPadCoreError.malformedFrame
            }
        default: throw IPadCoreError.malformedFrame
        }
    }

    private func receiveHelloAck(_ payload: Data) throws {
        guard peerID.isEmpty,
              try reducer.snapshot().session_phase == UInt32(SC_SESSION_PHASE_HELLO) else {
            throw IPadCoreError.malformedFrame
        }
        let hello = try IPadCoreABI.decodeSessionHello(payload)
        let required = UInt64(
            SC_SESSION_HELLO_FIELD_CAPS_V1
                | SC_SESSION_HELLO_FIELD_CHALLENGE_V1
                | SC_SESSION_HELLO_FIELD_NEEDS_PAIRING_V1
        )
        guard hello.kind == UInt32(SC_SESSION_HELLO_KIND_HELLO_ACK_V1),
              hello.accepted_role == UInt32(SC_SESSION_HELLO_ROLE_RECEIVER_V1),
              hello.supported_roles & UInt32(SC_SESSION_HELLO_ROLE_RECEIVER_V1) != 0,
              hello.auth_version == 1, hello.record_version == 1,
              hello.capability_version == 1, hello.frame_meta_version >= 2,
              hello.presence & required == required, hello.needs_pairing <= 1 else {
            throw IPadCoreError.malformedFrame
        }
        guard let peer = ipadResponderText(hello.peer_id),
              ipadResponderWithPeerID(peer, { sc_auth_peer_id_validate_v1(&$0) == SC_OK }) else {
            throw IPadCoreError.malformedFrame
        }
        let responderChallenge = withUnsafeBytes(of: hello.challenge) { Data($0) }
        guard responderChallenge.count == 32 else { throw IPadCoreError.malformedFrame }
        let enrollmentKey: Data?
        if hello.needs_pairing == 1 {
            guard hello.presence & UInt64(SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1) != 0 else {
                throw IPadCoreError.malformedFrame
            }
            let value = withUnsafeBytes(of: hello.enrollment_key) { Data($0) }
            guard value.count == 65 else { throw IPadCoreError.malformedFrame }
            enrollmentKey = value
        } else {
            guard hello.presence & UInt64(SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1) == 0 else {
                throw IPadCoreError.malformedFrame
            }
            enrollmentKey = nil
        }
        try execute(reducer.observeRecordVersion(hello.record_version))
        peerID = peer; peerName = ipadResponderText(hello.device_name) ?? "Receiver"
        peerCapabilityIntentVersion = hello.capability_intent_version
        peerMediaRecoveryVersion = hello.media_recovery_version
        let challengeID = artifactOwner.store(responderChallenge, slot: .responderChallenge)
        let peerKeyID = enrollmentKey.map { artifactOwner.store($0) }
        publish(.authenticating(peerName))
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_PEER_HELLO_ACK)) { event in
            IPadCanonicalSession.setIdentity(peer, in: &event)
            event.presence |= IPadCanonicalSession.Field.authVersion
            event.auth_version = 1
            IPadCanonicalSession.setArtifact(
                challengeID, field: IPadCanonicalSession.Field.challenge, in: &event)
            event.enrollment = hello.needs_pairing
            if let peerKeyID {
                IPadCanonicalSession.setArtifact(
                    peerKeyID, field: IPadCanonicalSession.Field.peerEnrollmentKey, in: &event)
            }
        })
    }

    private func receivePairSecret(_ payload: Data) throws {
        guard let pending = enrollmentOpen,
              let privateKey = localEnrollmentPrivateKey,
              let peerKey = artifactOwner.artifact(pending.peerKey),
              case .pairSecret(let sealed, let salt, let nonce) = try IPadCanonicalAuth.decode(payload)
        else { throw IPadCoreError.malformedFrame }
        var pairKey = try IPadCanonicalAuth.derivePairKey(
            privateScalar: privateKey, peerPublicKey: peerKey, salt: salt)
        defer { ipadZeroize(&pairKey) }
        var secret = try IPadCanonicalAuth.openPairSecret(
            sealed: sealed, pairKey: pairKey, nonce: nonce)
        defer { ipadZeroize(&secret) }
        let candidateID = artifactOwner.store(secret, slot: .activeSecret)
        enrollmentOpen = nil
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_ENROLLMENT_OPENED)) { event in
            IPadCanonicalSession.setOperation(pending.operation, in: &event)
            IPadCanonicalSession.setArtifact(
                candidateID, field: IPadCanonicalSession.Field.candidateCredential, in: &event)
        })
    }

    func beginMediaRecovery(reason: UInt32) throws {
        guard peerMediaRecoveryVersion == 1 else {
            onKeyframeRequested?(reason)
            return
        }
        if try mediaRecovery.snapshot().state
            == UInt32(SC_MEDIA_RECOVERY_STATE_FALLBACK_RELIABLE) {
            mediaRecoveryReason = UInt32(SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED)
            onKeyframeRequested?(reason)
            return
        }
        mediaRecoveryReason = reason
        try executeMediaRecovery(mediaRecovery.lossDetected())
    }

    func prepareMediaRecoveryAnchor(sourceFrameID: UInt64) throws
        -> IPadPreparedMediaRecoveryAnchor? {
        guard peerMediaRecoveryVersion == 1 else { return nil }
        let snapshot = try mediaRecovery.snapshot()
        guard snapshot.state == UInt32(SC_MEDIA_RECOVERY_STATE_ANCHOR_REQUESTED),
              let recoveryID = snapshot.recoveryID else { return nil }
        let identity = IPadMediaRecoveryIdentity(
            generation: snapshot.generation,
            recoveryID: recoveryID,
            sourceFrameID: sourceFrameID)
        let effects = try mediaRecovery.anchorPrepared(identity)
        guard effects.count == 1,
              case .submitAnchor(let submitted) = effects[0],
              submitted == identity else {
            throw IPadMediaRecoveryError.malformedEffect
        }
        return IPadPreparedMediaRecoveryAnchor(
            identity: identity,
            controlPayload: try IPadMediaRecoveryWire.encode(.anchor, identity: identity)
        )
    }

    func receiveMediaRecovery(_ payload: Data, type: IPadMediaRecoveryWireType) throws {
        guard ready, peerMediaRecoveryVersion == 1 else {
            throw IPadCoreError.malformedFrame
        }
        let identity = try IPadMediaRecoveryWire.decode(payload, expected: type)
        switch type {
        case .anchor: throw IPadCoreError.malformedFrame
        case .accepted:
            try executeMediaRecovery(mediaRecovery.receiverAccepted(identity))
        case .output:
            try executeMediaRecovery(mediaRecovery.receiverOutput(identity))
        }
    }

    func executeMediaRecovery(_ effects: [IPadMediaRecoveryEffect]) throws {
        for effect in effects {
            guard !terminal else { return }
            switch effect {
            case .pause, .resume:
                // TCP remains one ordered reliable chain. Only requestAnchor forces a new IDR.
                break
            case .requestAnchor:
                onKeyframeRequested?(mediaRecoveryReason)
            case .submitAnchor:
                throw IPadMediaRecoveryError.malformedEffect
            case .armTimer(let generation, let recoveryID, let timerID, let attempt):
                armMediaRecoveryTimer(
                    generation: generation, recoveryID: recoveryID,
                    timerID: timerID, attempt: attempt)
            case .cancelTimer(_, _, let timerID):
                if mediaRecoveryTimerID == timerID {
                    mediaRecoveryTimer?.cancel(); mediaRecoveryTimer = nil
                    mediaRecoveryTimerID = 0
                }
            case .fallback:
                mediaRecoveryTimer?.cancel()
                mediaRecoveryTimer = nil
                mediaRecoveryTimerID = 0
                mediaRecoveryReason = UInt32(SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED)
            case .recovered:
                mediaRecoveryReason = UInt32(SC_KEYFRAME_REQUEST_REASON_UNSPECIFIED)
            }
        }
    }

    private func armMediaRecoveryTimer(
        generation: UInt64, recoveryID: UInt64, timerID: UInt64, attempt: UInt32
    ) {
        guard timerID != 0, mediaRecoveryTimer == nil else {
            return fail("invalid media recovery timer")
        }
        mediaRecoveryTimerID = timerID
        let delay = min(3_000, 900 + Int(attempt) * 300)
        let item = DispatchWorkItem { [weak self] in self?.withLock {
            guard let self, !self.terminal, self.mediaRecoveryTimerID == timerID else { return }
            self.mediaRecoveryTimer = nil; self.mediaRecoveryTimerID = 0
            do {
                try self.executeMediaRecovery(self.mediaRecovery.timerFired(
                    generation: generation, recoveryID: recoveryID, timerID: timerID))
            } catch { self.fail("media recovery timer failed") }
        } }
        mediaRecoveryTimer = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + .milliseconds(delay), execute: item)
    }
}
