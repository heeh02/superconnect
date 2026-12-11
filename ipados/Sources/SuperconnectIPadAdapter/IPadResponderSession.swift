import Foundation
public final class IPadResponderSession: @unchecked Sendable {
    public typealias Approval = @Sendable (String, String, @escaping @Sendable (Bool) -> Void) -> Void
    public var onState: (@Sendable (IPadResponderState) -> Void)?
    public var onVideo: (@Sendable (IPadVideoAccessUnit) -> Void)?
    public var onVideoConfig: (@Sendable (IPadVideoConfig) -> Void)?
    public let sessionGeneration: UInt64
    let lock = NSRecursiveLock()
    let transport: any IPadByteTransport
    private let secureStore: any IPadPairSecretStoring
    private let localPeerID: String, deviceName: String
    private let screen: IPadReceiverScreen
    private let approval: Approval
    let reducer: IPadCanonicalSecureConnection
    let ingress: IPadStagedIngress
    let mediaRecoveryState = IPadReceiverMediaRecoveryState()
    let mediaRecoveryQueue = DispatchQueue(label: "superconnect.ipad.receiver-media-recovery")
    private let artifactOwner = IPadSessionArtifactOwner()
    var capability: IPadCanonicalCapability?
    var intentCapability: IPadCanonicalCapabilityIntent?
    var timer: DispatchWorkItem?
    var timerToken: UInt64 = 0
    var capabilityOperation: UInt64 = 0, openOperation: UInt64 = 0
    private var peerID = "", peerName = "Mac"
    private var peerCapabilityIntentVersion: UInt16 = 0
    var pendingInbound = [Data](), pendingInboundBytes = 0
    var ready = false, terminal = false
    public init(
        transport: any IPadByteTransport, secureStore: any IPadPairSecretStoring,
        localPeerID: String, deviceName: String, screen: IPadReceiverScreen,
        approval: @escaping Approval
    ) throws {
        self.transport = transport; self.secureStore = secureStore
        self.localPeerID = localPeerID; self.deviceName = deviceName
        self.screen = screen; self.approval = approval
        var rawGeneration = try IPadCanonicalAuth.randomBytes(count: 8).withUnsafeBytes {
            $0.loadUnaligned(as: UInt64.self)
        }
        rawGeneration &= UInt64(UInt32.max)
        if rawGeneration == 0 { rawGeneration = 1 }
        sessionGeneration = rawGeneration
        reducer = try IPadCanonicalSecureConnection(
            generation: rawGeneration, localIdentity: localPeerID)
        ingress = IPadStagedIngress(generation: rawGeneration)
        transport.onBytes = { [weak self] in self?.receive($0) }
        transport.onState = { [weak self] in self?.transportState($0) }
    }
    deinit { artifactOwner.clear() }
    public func start() {
        withLock {
            publish(.connecting)
            do { try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_START))) }
            catch { fail("session start failed") }
        }
    }
    public func close() {
        withLock {
            guard !terminal else { return }
            drive(UInt32(SC_SESSION_EVENT_CLOSE_REQUESTED))
        }
    }
    private func transportState(_ state: IPadTransportState) {
        withLock {
            switch state {
            case .ready:
                guard openOperation != 0 else { return fail("transport operation missing") }
                let operation = openOperation; openOperation = 0
                drive(UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
                    IPadCanonicalSession.setOperation(operation, in: &$0)
                }
            case .failed(let error): fail("network: \(error)")
            case .cancelled:
                terminal = true; ready = false; ingress.cancel(); timer?.cancel(); timer = nil
                capability?.close(); capability = nil
                intentCapability?.close(); intentCapability = nil
                pendingInbound.removeAll(keepingCapacity: false); pendingInboundBytes = 0
                mediaRecoveryState.clear(); clearSensitiveState(); publish(.closed)
            case .other: break
            }
        }
    }
    func route(_ frame: inout IPadSecureInboundFrame) throws {
        switch frame.channel {
        case 0:
            guard let envelope = frame.control else { throw IPadCoreError.malformedFrame }
            try control(frame.payload, kind: envelope.kind)
        case 1 where ready:
            drive(UInt32(SC_SESSION_EVENT_STREAMING_STARTED))
            onVideo?(try IPadCoreABI.decodeVideoAccessUnit(frame.payload, frameFlags: frame.flags))
        default: throw IPadCoreError.malformedFrame
        }
    }
    func pushIngress(_ input: Data?) throws -> IPadSecureInboundFrame? {
        if let bytes = input { return try reducer.push(bytes) }
        return try reducer.advanceBufferedInbound()
    }
    private func control(_ payload: Data, kind: UInt32) throws {
        switch kind {
        case UInt32(SC_CONTROL_KIND_HELLO_V1):
            let hello = try IPadCoreABI.decodeSessionHello(payload)
            guard hello.kind == UInt32(SC_SESSION_HELLO_KIND_HELLO_V1), peerID.isEmpty,
                  hello.desired_role == UInt32(SC_SESSION_HELLO_ROLE_SOURCE_V1),
                  hello.auth_version == 1, hello.record_version == 1,
                  hello.capability_version == 1,
                  hello.presence & UInt64(SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1) != 0 else {
                throw IPadCoreError.malformedFrame
            }
            guard let peer = ipadResponderText(hello.peer_id),
                  ipadResponderWithPeerID(peer, { sc_auth_peer_id_validate_v1(&$0) == SC_OK }) else {
                throw IPadCoreError.malformedFrame
            }
            let key = ipadResponderData(hello.enrollment_key)
            guard key.count == Int(SC_AUTH_P256_PUBLIC_BYTES) else {
                throw IPadCoreError.malformedFrame
            }
            try execute(reducer.observeRecordVersion(hello.record_version))
            peerID = peer; peerName = ipadResponderText(hello.device_name) ?? "Mac"
            peerCapabilityIntentVersion = hello.capability_intent_version
            let keyID = artifactOwner.store(key)
            publish(.authenticating(peerName))
            try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_PEER_HELLO)) { event in
                IPadCanonicalSession.setIdentity(peer, in: &event)
                event.presence |= IPadCanonicalSession.Field.authVersion
                event.auth_version = 1
                IPadCanonicalSession.setArtifact(
                    keyID, field: IPadCanonicalSession.Field.peerEnrollmentKey, in: &event)
            })
        case UInt32(SC_CONTROL_KIND_AUTH_V1):
            let auth = try IPadCanonicalAuth.decode(payload)
            guard case .auth(let proof, let challenge) = auth, !peerID.isEmpty else {
                throw IPadCoreError.malformedFrame
            }
            let proofID = artifactOwner.store(proof)
            let challengeID = artifactOwner.store(challenge, slot: .initiatorChallenge)
            try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_PEER_AUTH)) { event in
                IPadCanonicalSession.setArtifact(
                    proofID, field: IPadCanonicalSession.Field.proof, in: &event)
                IPadCanonicalSession.setArtifact(
                    challengeID, field: IPadCanonicalSession.Field.peerChallenge, in: &event)
            })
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
        case UInt32(SC_CONTROL_KIND_VIDEO_CONFIG_V1):
            guard ready else { throw IPadCoreError.malformedFrame }
            onVideoConfig?(try IPadCoreABI.decodeVideoConfig(payload))
        case UInt32(SC_CONTROL_KIND_RECOVERY_ANCHOR_V1):
            try receiveRecoveryAnchor(payload)
        case UInt32(SC_CONTROL_KIND_PING_V1), UInt32(SC_CONTROL_KIND_BYE_V1):
            guard ready else { throw IPadCoreError.malformedFrame }
            let value = try IPadCoreABI.decodeSessionControl(payload)
            if value.kind == UInt32(SC_SESSION_CONTROL_KIND_BYE_V1) { close(); return }
            if value.kind == UInt32(SC_SESSION_CONTROL_KIND_PING_V1) {
                var pong = ScSessionControlWireV1()
                pong.kind = UInt32(SC_SESSION_CONTROL_KIND_PONG_V1)
                pong.presence = value.presence | UInt32(SC_SESSION_CONTROL_FIELD_T1_V1)
                pong.sequence = value.sequence; pong.t0 = value.t0
                pong.t1 = UInt64(DispatchTime.now().uptimeNanoseconds / 1_000)
                try sendControl(IPadCoreABI.encodeSessionControl(&pong))
            }
        default: throw IPadCoreError.malformedFrame
        }
    }
    func execute(_ effects: [IPadSecureConnectionEffect]) throws {
        for effect in effects {
            switch effect {
            case .session(let value): try executeSession(value)
            case .prepareRecord(let operation):
                defer { clearSensitiveState() }
                let next = try reducer.recordMaterialPrepared(
                    operation: operation, secret: artifactOwner.artifact(.activeSecret),
                    responder: artifactOwner.artifact(.responderChallenge),
                    initiator: artifactOwner.artifact(.initiatorChallenge))
                try execute(next)
            case .activateRecords(let operation):
                try execute(reducer.recordsActivated(operation: operation, success: true))
            case .disposeRecords: clearSensitiveState()
            }
        }
    }
    private func executeSession(_ effect: IPadSessionEffect) throws {
            switch Int(effect.type) {
            case SC_SESSION_EFFECT_OPEN_TRANSPORT:
                guard openOperation == 0, effect.operation != 0 else {
                    throw IPadSessionError.malformedCoreOutput
                }
                openOperation = effect.operation
                transport.start()
            case SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER: arm(effect.timerToken)
            case SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER: cancel(effect.timerToken)
            case SC_SESSION_EFFECT_LOAD_CREDENTIAL: try loadCredential(effect)
            case SC_SESSION_EFFECT_REQUEST_ENROLLMENT_APPROVAL: try requestApproval(effect)
            case SC_SESSION_EFFECT_PREPARE_ENROLLMENT: try prepareEnrollment(effect)
            case SC_SESSION_EFFECT_GENERATE_CHALLENGE: try generateChallenge(effect)
            case SC_SESSION_EFFECT_SEND_HELLO_ACK: try sendHelloAck(effect)
            case SC_SESSION_EFFECT_SEND_ENROLLMENT: try sendEnrollment(effect)
            case SC_SESSION_EFFECT_VERIFY_PEER_PROOF: try verifyPeer(effect)
            case SC_SESSION_EFFECT_CLAIM_ADMISSION: claim(effect)
            case SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF: try createMutualProof(effect)
            case SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK: try submitAuthAck(effect)
            case SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK: try submitFinalHello(effect)
            case SC_SESSION_EFFECT_WRITE_CREDENTIAL: writeCredential(effect)
            case SC_SESSION_EFFECT_CANCEL_CREDENTIAL_WRITE: clearSensitiveState()
            case SC_SESSION_EFFECT_COMMIT_CAPABILITIES: beginCapabilities(effect)
            case SC_SESSION_EFFECT_NOTIFY_READY: try notifyReady()
            case SC_SESSION_EFFECT_NOTIFY_STREAMING: publish(.streaming(peerName))
            case SC_SESSION_EFFECT_CLOSE_TRANSPORT: transport.cancel()
            case SC_SESSION_EFFECT_NOTIFY_CLOSED:
                terminal = true; ready = false; ingress.cancel()
                mediaRecoveryState.clear()
                clearSensitiveState(); publish(.closed)
            case SC_SESSION_EFFECT_RELEASE_ADMISSION: ready = false
            case SC_SESSION_EFFECT_NOTIFY_FATAL: fail("session fatal \(effect.fatalReason)")
            default: throw IPadSessionError.malformedCoreOutput
            }
    }
    private func loadCredential(_ effect: IPadSessionEffect) throws {
        let secret = try secureStore.pairSecret(for: peerID)
        guard secret == nil || secret?.count == Int(SC_AUTH_PAIR_SECRET_BYTES) else { throw IPadAuthError.invalidValue }
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_CREDENTIAL_LOADED)) { event in
            IPadCanonicalSession.setOperation(effect.operation, in: &event)
            if let secret {
                event.credential_state = UInt32(SC_SESSION_CREDENTIAL_PRESENT)
                let identifier = artifactOwner.store(secret, slot: .activeSecret)
                IPadCanonicalSession.setArtifact(
                    identifier, field: IPadCanonicalSession.Field.credential, in: &event)
            } else { event.credential_state = UInt32(SC_SESSION_CREDENTIAL_MISSING) }
        })
    }
    private func requestApproval(_ effect: IPadSessionEffect) throws {
        let operation = effect.operation
        let ingressCompletion = try ingress.holdCompletion()
        publish(.awaitingApproval(peerName))
        approval(peerID, peerName) { [weak self] approved in
            self?.withLock {
                guard let self, !self.terminal else { return }
                do { try self.execute(self.reducer.apply(type: UInt32(SC_SESSION_EVENT_ENROLLMENT_APPROVED)) {
                    IPadCanonicalSession.setOperation(operation, in: &$0)
                    $0.approved = approved ? 1 : 0
                }) } catch { self.fail("pairing approval failed") }
                self.completeIngress(ingressCompletion)
            }
        }
    }
    private func prepareEnrollment(_ effect: IPadSessionEffect) throws {
        guard let peerKey = artifactOwner.artifact(effect.peerEnrollmentKey) else {
            throw IPadSessionError.malformedCoreOutput
        }
        var privateKey = try IPadCanonicalAuth.randomBytes(count: 32)
        defer { ipadZeroize(&privateKey) }
        let publicKey = try IPadCanonicalAuth.publicKey(privateScalar: privateKey)
        var secret = try IPadCanonicalAuth.randomBytes(count: 32)
        defer { ipadZeroize(&secret) }
        var challenge = try IPadCanonicalAuth.randomBytes(count: 32)
        defer { ipadZeroize(&challenge) }
        var salt = try IPadCanonicalAuth.randomBytes(count: 16)
        defer { ipadZeroize(&salt) }
        var nonce = try IPadCanonicalAuth.randomBytes(count: 12)
        defer { ipadZeroize(&nonce) }
        var pairKey = try IPadCanonicalAuth.derivePairKey(
            privateScalar: privateKey, peerPublicKey: peerKey, salt: salt)
        defer { ipadZeroize(&pairKey) }
        var sealed = try IPadCanonicalAuth.sealPairSecret(
            secret: secret, pairKey: pairKey, nonce: nonce)
        defer { ipadZeroize(&sealed) }
        artifactOwner.replace(publicKey, at: 1)
        let credentialID = artifactOwner.store(secret, slot: .activeSecret)
        let challengeID = artifactOwner.store(challenge, slot: .responderChallenge)
        let envelopeID = artifactOwner.storeEnvelope(
            .init(sealed: sealed, salt: salt, nonce: nonce))
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_ENROLLMENT_PREPARED)) { event in
            IPadCanonicalSession.setOperation(effect.operation, in: &event)
            IPadCanonicalSession.setArtifact(credentialID,
                field: IPadCanonicalSession.Field.candidateCredential, in: &event)
            IPadCanonicalSession.setArtifact(challengeID,
                field: IPadCanonicalSession.Field.challenge, in: &event)
            IPadCanonicalSession.setArtifact(envelopeID,
                field: IPadCanonicalSession.Field.envelope, in: &event)
        })
    }
    private func generateChallenge(_ effect: IPadSessionEffect) throws {
        var challenge = try IPadCanonicalAuth.randomBytes(count: 32)
        defer { ipadZeroize(&challenge) }
        let identifier = artifactOwner.store(challenge, slot: .responderChallenge)
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_CHALLENGE_GENERATED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0)
            IPadCanonicalSession.setArtifact(
                identifier, field: IPadCanonicalSession.Field.challenge, in: &$0)
        })
    }
    private func sendHelloAck(
        _ effect: IPadSessionEffect, completion: (@Sendable (Bool) -> Void)? = nil
    ) throws {
        var value = ScSessionHelloWireV1()
        value.kind = UInt32(SC_SESSION_HELLO_KIND_HELLO_ACK_V1)
        value.protocol_version = 2; value.record_version = 1
        value.capability_version = 1; value.capability_intent_version = 2
        value.frame_meta_version = 2
        value.media_recovery_version = 1
        value.supported_roles = UInt32(SC_SESSION_HELLO_ROLE_RECEIVER_V1)
        value.accepted_role = UInt32(SC_SESSION_HELLO_ROLE_RECEIVER_V1)
        value.presence = UInt64(SC_SESSION_HELLO_FIELD_CAPS_V1)
        value.codecs = UInt32(SC_SESSION_HELLO_CODEC_H264_V1)
        value.caps_presence = UInt32(SC_SESSION_HELLO_CAP_SCREEN_WIDTH_V1
            | SC_SESSION_HELLO_CAP_SCREEN_HEIGHT_V1 | SC_SESSION_HELLO_CAP_SCALE_V1
            | SC_SESSION_HELLO_CAP_REFRESH_RATE_V1)
        value.screen_width = screen.width; value.screen_height = screen.height
        value.scale = screen.scale; value.refresh_rate = screen.maximumRefreshRate
        ipadResponderSetText("pad", into: &value.legacy_role)
        ipadResponderSetText(localPeerID, into: &value.peer_id)
        ipadResponderSetText("ipados", into: &value.platform)
        ipadResponderSetText(deviceName, into: &value.device_name)
        if effect.authVersion != 0 {
            value.auth_version = effect.authVersion
            guard let challenge = artifactOwner.artifact(effect.challenge) else {
                throw IPadSessionError.malformedCoreOutput
            }
            value.presence |= UInt64(SC_SESSION_HELLO_FIELD_CHALLENGE_V1
                | SC_SESSION_HELLO_FIELD_NEEDS_PAIRING_V1)
            ipadResponderCopy(challenge, into: &value.challenge)
            value.needs_pairing = effect.enrollment ? 1 : 0
            if effect.enrollment {
                guard let key = artifactOwner.artifact(effect.localEnrollmentKey) else {
                    throw IPadSessionError.malformedCoreOutput
                }
                value.presence |= UInt64(SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1)
                ipadResponderCopy(key, into: &value.enrollment_key)
            }
        }
        try sendControl(IPadCoreABI.encodeSessionHello(&value), completion: completion)
    }
    private func sendEnrollment(_ effect: IPadSessionEffect) throws {
        guard let value = artifactOwner.envelope(effect.envelope) else {
            throw IPadSessionError.malformedCoreOutput
        }
        try sendControl(IPadCanonicalAuth.encode(
            .pairSecret(sealed: value.sealed, salt: value.salt, nonce: value.nonce)))
    }
    private func verifyPeer(_ effect: IPadSessionEffect) throws {
        guard let secret = artifactOwner.artifact(effect.credential),
              let challenge = artifactOwner.artifact(effect.challenge),
              let proof = artifactOwner.artifact(effect.proof) else {
            throw IPadSessionError.malformedCoreOutput
        }
        let valid = try IPadCanonicalAuth.verifyProof(
            proof, secret: secret, nonce: challenge, prover: peerID, verifier: localPeerID)
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_PEER_PROOF_VERIFIED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0); $0.valid = valid ? 1 : 0
        })
    }
    private func claim(_ effect: IPadSessionEffect) {
        drive(UInt32(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0)
            IPadCanonicalSession.setArtifact(
                1, field: IPadCanonicalSession.Field.admissionClaim, in: &$0)
        }
    }
    private func createMutualProof(_ effect: IPadSessionEffect) throws {
        guard let secret = artifactOwner.artifact(effect.credential),
              let challenge = artifactOwner.artifact(effect.challenge)
        else { throw IPadSessionError.malformedCoreOutput }
        var proof = try IPadCanonicalAuth.createProof(
            secret: secret, nonce: challenge, prover: localPeerID, verifier: peerID)
        defer { ipadZeroize(&proof) }
        try execute(reducer.apply(type: UInt32(SC_SESSION_EVENT_MUTUAL_PROOF_CREATED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0)
            IPadCanonicalSession.setArtifact(
                artifactOwner.store(proof), field: IPadCanonicalSession.Field.proof, in: &$0)
        })
    }
    private func submitAuthAck(_ effect: IPadSessionEffect) throws {
        guard let proof = artifactOwner.artifact(effect.proof) else {
            throw IPadSessionError.malformedCoreOutput
        }
        try sendControl(IPadCanonicalAuth.encode(.authAck(proof: proof))) { [weak self] success in
            self?.completeFinalAck(operation: effect.operation, success: success)
        }
    }

    private func submitFinalHello(_ effect: IPadSessionEffect) throws {
        try sendHelloAck(effect) { [weak self] success in
            self?.completeFinalAck(operation: effect.operation, success: success)
        }
    }

    private func completeFinalAck(operation: UInt64, success: Bool) {
        if !success { return fail("final authentication acknowledgement failed") }
        drive(UInt32(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED)) {
            IPadCanonicalSession.setOperation(operation, in: &$0); $0.success = 1
        }
    }
    private func writeCredential(_ effect: IPadSessionEffect) {
        let success: Bool
        do {
            guard let secret = artifactOwner.artifact(effect.credential),
                  artifactOwner.bind(.activeSecret, to: effect.credential) else {
                throw IPadSessionError.malformedCoreOutput
            }
            try secureStore.storePairSecretIfAbsent(secret, for: peerID)
            success = true
        } catch { success = false }
        drive(UInt32(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED)) {
            IPadCanonicalSession.setOperation(effect.operation, in: &$0); $0.success = success ? 1 : 0
        }
    }
    private func beginCapabilities(_ effect: IPadSessionEffect) {
        guard capabilityOperation == 0 else { return fail("duplicate capability operation") }
        capabilityOperation = effect.operation
        let send: (Data, @escaping @Sendable (Bool) -> Void) throws -> Void = {
            [weak self] payload, completion in
            guard let self else { completion(false); return }
            try self.sendControl(payload, completion: completion)
        }
        if peerCapabilityIntentVersion == UInt16(SC_CAPABILITY_INTENT_API_VERSION_V2) {
            let owner = IPadCanonicalCapabilityIntent(
                send: send,
                complete: { [weak self] success in self?.completeCapabilities(success) },
                mode: .selectorResponder)
            intentCapability = owner
            do { try owner.start(generation: sessionGeneration) }
            catch {
                capabilityOperation = 0
                intentCapability = nil
                fail("capability intent owner initialization failed")
            }
        } else {
            capability = IPadCanonicalCapability(
                send: send,
                complete: { [weak self] success in self?.completeCapabilities(success) },
                mode: .selectorReceiver)
        }
    }
    private func completeCapabilities(_ success: Bool) {
        withLock {
            let operation = capabilityOperation; capabilityOperation = 0
            drive(UInt32(SC_SESSION_EVENT_CAPABILITIES_COMMITTED)) {
                IPadCanonicalSession.setOperation(operation, in: &$0); $0.success = success ? 1 : 0
            }
        }
    }
    private func notifyReady() throws {
        let snapshot = try reducer.snapshot()
        guard snapshot.records_active == 1, snapshot.invariants_hold == 1 else {
            throw IPadSessionError.malformedCoreOutput
        }
        ready = true; publish(.ready(peerName))
    }

    func sendControl(
        _ payload: Data, completion: (@Sendable (Bool) -> Void)? = nil
    ) throws {
        let frame = try reducer.sealFrame(channel: 0, flags: 0, payload: payload)
        let ingressCompletion = try ingress.holdCompletion()
        transport.send(frame) { [weak self] success in self?.withLock {
            guard let self, !self.terminal else { return }
            if let completion { completion(success) }
            else if !success { self.fail("send failed") }
            self.completeIngress(ingressCompletion)
        } }
    }
    private func arm(_ token: UInt64) {
        guard token != 0, timer == nil else { return fail("invalid session timer") }
        timerToken = token
        let item = DispatchWorkItem { [weak self] in self?.withLock {
            guard let self, self.timerToken == token else { return }
            self.timer = nil; self.timerToken = 0
            self.drive(UInt32(SC_SESSION_EVENT_TIMER_FIRED)) {
                $0.presence |= IPadCanonicalSession.Field.timer; $0.timer_token = token
            }
        } }
        timer = item; DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 30, execute: item)
    }
    private func cancel(_ token: UInt64) {
        guard timerToken == token else { return }
        timer?.cancel(); timer = nil; timerToken = 0
    }
    private func drive(
        _ type: UInt32, configure: (inout ScSessionEventV1) -> Void = { _ in }
    ) {
        guard !terminal else { return }
        do { try execute(reducer.apply(type: type, configure: configure)) }
        catch { fail("session reducer rejected platform completion") }
    }
    func clearSensitiveState() { artifactOwner.clear() }
}
