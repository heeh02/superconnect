import Foundation

private enum CheckError: Error { case failed(String) }

private final class RuntimeTransport: IPadByteTransport, @unchecked Sendable {
    var onBytes: (@Sendable (Data) -> Void)?
    var onState: (@Sendable (IPadTransportState) -> Void)?
    private(set) var sent = [Data]()
    private var completions = [@Sendable (Bool) -> Void]()
    private(set) var cancelled = false

    func start() { onState?(.ready) }
    func send(_ bytes: Data, completion: @escaping @Sendable (Bool) -> Void) {
        sent.append(bytes); completions.append(completion)
    }
    func cancel() { cancelled = true }
    func deliver(_ bytes: Data) { onBytes?(bytes) }
    func completeNext(_ success: Bool = true) {
        precondition(!completions.isEmpty); completions.removeFirst()(success)
    }
    func takeSent() -> Data { precondition(!sent.isEmpty); return sent.removeFirst() }
    var pendingCompletions: Int { completions.count }
}

private final class RuntimePairStore: IPadPairSecretStoring, @unchecked Sendable {
    var secrets: [String: Data]
    init(_ secrets: [String: Data]) { self.secrets = secrets }
    func pairSecret(for peerID: String) throws -> Data? { secrets[peerID] }
    func storePairSecretIfAbsent(_ secret: Data, for peerID: String) throws {
        if let current = secrets[peerID], current != secret { throw CheckError.failed("secret replaced") }
        secrets[peerID] = secret
    }
}

private final class RuntimeObservations: @unchecked Sendable {
    var states = [IPadResponderState]()
    var video = [IPadVideoAccessUnit]()
    var approvals = 0
}

@main
enum IPadCanonicalRuntimeCheck {
    static func main() throws {
        try IPadCoreABI.validate()
        try checkCommercialGrant()
        try checkSensitiveArtifactOwner()
        try checkListenerLifecycle()
        try checkAuth()
        try checkRecord()
        try checkSession()
        try checkSecureConnection()
        try checkStagedIngressIsolation()
        try checkCapability()
        try checkH264Parser()
        try checkReceiverProgress()
        try checkResponderRejection()
        try checkResponderEnrollment()
        try checkResponderSession()
        try checkResponderCoalescedRejections()
        print("ipados_canonical_runtime_ok")
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw CheckError.failed(message) }
    }

    private static func checkSensitiveArtifactOwner() throws {
        var wiped = [[UInt8]]()
        let owner = IPadSessionArtifactOwner(wipe: { value in
            value.resetBytes(in: value.indices)
            wiped.append(Array(value))
        })
        let secret = owner.store(Data(repeating: 0xa1, count: 32), slot: .activeSecret)
        let responder = owner.store(
            Data(repeating: 0xb2, count: 32), slot: .responderChallenge)
        let initiator = owner.store(
            Data(repeating: 0xc3, count: 32), slot: .initiatorChallenge)
        let envelope = owner.storeEnvelope(.init(
            sealed: Data(repeating: 0xd4, count: 32),
            salt: Data(repeating: 0xe5, count: 16),
            nonce: Data(repeating: 0xf6, count: 12)
        ))
        try require(owner.artifact(secret) != nil && owner.artifact(responder) != nil
            && owner.artifact(initiator) != nil && owner.envelope(envelope) != nil,
                    "sensitive artifact owner did not retain one transaction")
        owner.clear()
        try require(owner.isEmpty && wiped.count == 6
            && wiped.allSatisfy({ $0.allSatisfy({ $0 == 0 }) }),
                    "sensitive artifact owner did not zeroize every buffer")
        owner.clear()
        try require(wiped.count == 6, "sensitive artifact owner cleanup was not idempotent")
    }

    private static func checkCommercialGrant() throws {
        let vectorURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("commercial/test-vectors/sc-license-v1.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: vectorURL))
        guard let vector = object as? [String: Any],
              let token = vector["token"] as? String,
              let issuer = vector["issuer"] as? String,
              let audience = vector["audience"] as? String,
              let publicHex = vector["publicKeySEC1Hex"] as? String,
              let deviceHex = vector["deviceKeyThumbprintHex"] as? String,
              let now = vector["wallClockUnixSeconds"] as? NSNumber,
              let trusted = vector["lastTrustedServerUnixSeconds"] as? NSNumber,
              let publicKey = hexData(publicHex),
              let device = hexData(deviceHex) else {
            throw CheckError.failed("commercial vector malformed")
        }
        let verified = try IPadCommercialGrantVerifier.verify(
            token: Data(token.utf8),
            publicKey: publicKey,
            issuer: issuer,
            audience: audience,
            deviceThumbprint: device,
            now: now.uint64Value,
            trustedServerTime: trusted.uint64Value
        )
        try require(
            verified.grant == .supporter && !verified.offlineGrace && verified.version == 4,
            "commercial verifier vector mismatch"
        )
        do {
            _ = try IPadCommercialGrantVerifier.verify(
                token: Data(token.utf8),
                publicKey: publicKey,
                issuer: issuer,
                audience: audience,
                deviceThumbprint: Data(repeating: 0x45, count: 32),
                now: now.uint64Value,
                trustedServerTime: trusted.uint64Value
            )
            throw CheckError.failed("commercial verifier accepted wrong device")
        } catch is IPadCommercialGrantError {}
    }

    private static func hexData(_ value: String) -> Data? {
        guard value.count.isMultiple(of: 2), value.allSatisfy({ $0.isHexDigit }) else {
            return nil
        }
        var result = Data(capacity: value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else { return nil }
            result.append(byte)
            index = next
        }
        return result
    }

    private static func checkListenerLifecycle() throws {
        let listener = try IPadCanonicalListenerLifecycle(retryDelaysMs: [10, 20])
        let started = try listener.apply(.appStarted)
        guard case .start(.wired, let firstAttempt)? = started.first(where: {
            if case .start = $0 { return true }; return false
        }) else { throw CheckError.failed("listener start effect missing") }
        try require(firstAttempt != 0, "listener attempt is zero")

        let failed = try listener.apply(.bindFailed(route: .wired, attemptID: firstAttempt))
        guard case .armTimer(.wired, let token, 10)? = failed.first(where: {
            if case .armTimer = $0 { return true }; return false
        }) else { throw CheckError.failed("listener retry effect missing") }
        try require(try listener.apply(.timerFired(route: .wired, token: token + 1)).isEmpty,
                    "stale listener timer was accepted")

        let retried = try listener.apply(.timerFired(route: .wired, token: token))
        guard case .start(.wired, let secondAttempt)? = retried.first(where: {
            if case .start = $0 { return true }; return false
        }) else { throw CheckError.failed("listener retry start missing") }
        try require(secondAttempt != firstAttempt, "listener attempt did not advance")
        let ready = try listener.apply(.bindSucceeded(route: .wired, attemptID: secondAttempt))
        try require(ready == [.status(.listening(route: .wired, attemptID: secondAttempt))],
                    "listener did not enter listening")

        let stopped = try listener.apply(.appStopped)
        try require(stopped.contains(.stop(route: .wired, attemptID: secondAttempt)),
                    "listener stop effect missing")
        try require(try listener.apply(.bindSucceeded(
            route: .wired, attemptID: secondAttempt)).isEmpty, "late bind succeeded")
    }

    private static func checkAuth() throws {
        let secret = Data((0..<32).map(UInt8.init))
        let nonce = Data((32..<64).map(UInt8.init))
        let proof = try IPadCanonicalAuth.createProof(
            secret: secret, nonce: nonce, prover: "source", verifier: "receiver")
        try require(try IPadCanonicalAuth.verifyProof(
            proof, secret: secret, nonce: nonce, prover: "source", verifier: "receiver"),
            "proof did not verify")
        var changed = proof; changed[0] ^= 1
        try require(try !IPadCanonicalAuth.verifyProof(
            changed, secret: secret, nonce: nonce, prover: "source", verifier: "receiver"),
            "tampered proof verified")
        let encoded = try IPadCanonicalAuth.encode(.auth(proof: proof, challenge: nonce))
        try require(try IPadCanonicalAuth.decode(encoded) == .auth(proof: proof, challenge: nonce),
                    "auth wire mismatch")

        var first = Data(repeating: 0, count: 32); first[31] = 1
        var second = Data(repeating: 0, count: 32); second[31] = 2
        let firstPublic = try IPadCanonicalAuth.publicKey(privateScalar: first)
        let secondPublic = try IPadCanonicalAuth.publicKey(privateScalar: second)
        let salt = Data(repeating: 9, count: 16)
        let firstKey = try IPadCanonicalAuth.derivePairKey(
            privateScalar: first, peerPublicKey: secondPublic, salt: salt)
        let secondKey = try IPadCanonicalAuth.derivePairKey(
            privateScalar: second, peerPublicKey: firstPublic, salt: salt)
        try require(firstKey == secondKey, "ECDH pair keys differ")
        _ = try IPadCanonicalAuth.sealPairSecret(
            secret: secret, pairKey: firstKey, nonce: Data(repeating: 7, count: 12))
    }

    private static func checkRecord() throws {
        let secret = Data((0..<32).map { UInt8($0 ^ 0x5a) })
        let responderChallenge = Data(repeating: 0xa1, count: 32)
        let initiatorChallenge = Data(repeating: 0xb2, count: 32)
        let source = try IPadCanonicalRecordRuntime(
            pairSecret: secret, initiatorPeerID: "source", responderPeerID: "receiver",
            responderChallenge: responderChallenge, initiatorChallenge: initiatorChallenge,
            role: .initiator)
        let receiver = try IPadCanonicalRecordRuntime(
            pairSecret: secret, initiatorPeerID: "source", responderPeerID: "receiver",
            responderChallenge: responderChallenge, initiatorChallenge: initiatorChallenge,
            role: .responder)
        let video = Data("annex-b-video".utf8)
        let sealed = try source.seal(channel: 1, flags: 1, plaintext: video)
        var corrupted = sealed; corrupted[corrupted.count - 1] ^= 1
        do {
            _ = try receiver.open(channel: 1, record: corrupted)
            throw CheckError.failed("tampered record opened")
        } catch IPadRecordError.coreFailure { }
        let opened = try receiver.open(channel: 1, record: sealed)
        try require(opened.flags == 1 && opened.payload == video, "video record mismatch")
        let pong = Data("pong".utf8)
        let response = try receiver.seal(channel: 0, flags: 0, plaintext: pong)
        try require(try source.open(channel: 0, record: response).payload == pong,
                    "control record mismatch")
    }

    private static func checkSession() throws {
        let session = try IPadCanonicalSession(generation: 41, localIdentity: "receiver")
        let start = try session.apply(type: UInt32(SC_SESSION_EVENT_START))
        guard start.count == 2, start[0].type == UInt32(SC_SESSION_EFFECT_OPEN_TRANSPORT),
              start[0].operation != 0 else { throw CheckError.failed("open transport effect missing") }
        try require(start[1].type == UInt32(SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER),
                    "handshake timer missing")
        _ = try session.apply(type: UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
            IPadCanonicalSession.setOperation(start[0].operation, in: &$0)
        }
        try require(try session.phase() == UInt32(SC_SESSION_PHASE_HELLO),
                    "responder did not enter hello")
    }

    private static func checkSecureConnection() throws {
        let connection = try IPadCanonicalSecureConnection(
            generation: 42, localIdentity: "receiver")
        let started = try connection.apply(type: UInt32(SC_SESSION_EVENT_START))
        guard started.count == 2,
              case .session(let open) = started[0],
              open.type == UInt32(SC_SESSION_EFFECT_OPEN_TRANSPORT),
              case .session(let timer) = started[1],
              timer.type == UInt32(SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER) else {
            throw CheckError.failed("combined secure Session start effects missing")
        }
        try require(try connection.observeRecordVersion(1).isEmpty,
                    "record version observation emitted an unexpected effect")
        _ = try connection.apply(type: UInt32(SC_SESSION_EVENT_TRANSPORT_OPENED)) {
            IPadCanonicalSession.setOperation(open.operation, in: &$0)
        }
        let snapshot = try connection.snapshot()
        try require(snapshot.session_phase == UInt32(SC_SESSION_PHASE_HELLO)
                    && snapshot.records_required == 1 && snapshot.records_active == 0,
                    "combined secure owner did not enter required-record Hello")
    }

    private static func checkStagedIngressIsolation() throws {
        let ingress = IPadStagedIngress(generation: 501)
        var log = [String](), index = 0
        var completion: IPadStagedIngressCompletion?
        let frames = [
            IPadSecureInboundFrame(channel: 0, flags: 0, payload: Data([1]),
                                   control: .init(kind: 1, detail: 0)),
            IPadSecureInboundFrame(channel: 0, flags: 0, payload: Data([2]),
                                   control: .init(kind: 2, detail: 0))
        ]
        func push(_ bytes: Data?) throws -> IPadSecureInboundFrame? {
            log.append(bytes == nil ? "push-empty" : "push-bytes")
            guard index < frames.count else { return nil }
            defer { index += 1 }
            return frames[index]
        }
        func route(_ frame: inout IPadSecureInboundFrame) throws {
            log.append("route-\(frame.payload[0])")
            if frame.payload[0] == 1 {
                log.append("effect-await")
                completion = try ingress.holdCompletion()
            } else { log.append("effect-complete") }
        }
        try ingress.begin(Data([0xaa]), push: push, route: route)
        try require(log == ["push-bytes", "route-1", "effect-await"],
                    "staged ingress crossed an incomplete typed effect")
        guard let completion else { throw CheckError.failed("staged completion missing") }
        log.append("completion")
        try ingress.complete(completion, push: push, route: route)
        try require(log == ["push-bytes", "route-1", "effect-await", "completion",
                            "push-empty", "route-2", "effect-complete", "push-empty"],
                    "staged ingress route/effect ordering mismatch")

        let empty = IPadStagedIngress(generation: 502)
        var emptyRoutes = 0
        do {
            try empty.begin(Data(), push: { _ in nil }, route: { _ in emptyRoutes += 1 })
            throw CheckError.failed("empty socket ingress was accepted")
        } catch IPadStagedIngressError.emptyInput { }
        try require(empty.isTerminal && emptyRoutes == 0,
                    "empty socket ingress did not fail closed")

        let routeFailure = IPadStagedIngress(generation: 503)
        var failurePushes = 0, failureRoutes = 0
        do {
            try routeFailure.begin(Data([1]), push: { input in
                failurePushes += 1
                return input == nil ? frames[1] : frames[0]
            }, route: { _ in
                failureRoutes += 1
                throw CheckError.failed("injected route failure")
            })
            throw CheckError.failed("route failure was accepted")
        } catch let CheckError.failed(message) {
            try require(message == "injected route failure", "unexpected route failure")
        }
        try require(routeFailure.isTerminal && failurePushes == 1 && failureRoutes == 1,
                    "route failure advanced to the next staged frame")

        let unconsumed = IPadStagedIngress(generation: 506)
        var unconsumedToken: IPadStagedIngressCompletion?, unconsumedPushes = 0
        func unconsumedPush(_ input: Data?) throws -> IPadSecureInboundFrame? {
            unconsumedPushes += 1
            if input == nil { throw CheckError.failed("empty drain with outstanding view") }
            return frames[0]
        }
        try unconsumed.begin(Data([1]), push: unconsumedPush, route: { _ in
            unconsumedToken = try unconsumed.holdCompletion()
        })
        guard let unconsumedToken else { throw CheckError.failed("unconsumed fixture missing") }
        do {
            try unconsumed.complete(unconsumedToken, push: unconsumedPush, route: { _ in })
            throw CheckError.failed("empty drain with outstanding view was accepted")
        } catch let CheckError.failed(message) {
            try require(message == "empty drain with outstanding view",
                        "unexpected empty-drain failure")
        }
        try require(unconsumed.isTerminal && unconsumedPushes == 2,
                    "rejected empty drain did not fail closed")

        let stale = IPadStagedIngress(generation: 504)
        var staleCompletion: IPadStagedIngressCompletion?, staleRoutes = 0, stalePushes = 0
        func stalePush(_ input: Data?) throws -> IPadSecureInboundFrame? {
            stalePushes += 1
            return input == nil ? frames[1] : frames[0]
        }
        try stale.begin(Data([1]), push: stalePush, route: { _ in
            staleRoutes += 1; staleCompletion = try stale.holdCompletion()
        })
        guard let valid = staleCompletion else { throw CheckError.failed("stale fixture missing") }
        let forged = IPadStagedIngressCompletion(
            generation: valid.generation + 1, operation: valid.operation,
            identifier: valid.identifier)
        do {
            try stale.complete(forged, push: stalePush, route: { _ in staleRoutes += 1 })
            throw CheckError.failed("stale staged completion was accepted")
        } catch IPadStagedIngressError.staleCompletion { }
        try require(stale.isTerminal && stalePushes == 1 && staleRoutes == 1,
                    "stale generation routed a later frame")

        let cancelled = IPadStagedIngress(generation: 505)
        cancelled.cancel()
        do {
            try cancelled.begin(Data([1]), push: { _ in frames[0] }, route: { _ in })
            throw CheckError.failed("cancelled staged ingress restarted")
        } catch IPadStagedIngressError.invalidState { }
        try require(cancelled.isTerminal, "cancelled staged ingress was not terminal")
    }

    private static func checkCapability() throws {
        var selection: Data?, selectionCompletion: (@Sendable (Bool) -> Void)?, completed = false
        let receiver = IPadCanonicalCapability(
            send: { selection = $0; selectionCompletion = $1 }, complete: { completed = $0 })
        var config = ScCapabilityConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScCapabilityConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1)
        config.generation = 77
        config.authorized_capabilities = (UInt64(1) << 0) | (UInt64(1) << 8) | (UInt64(1) << 16)
        config.side = UInt8(SC_CAPABILITY_SIDE_OFFERER)
        config.local_role = UInt8(SC_CAPABILITY_ROLE_HOST)
        config.desired_peer_role = UInt8(SC_CAPABILITY_ROLE_RECEIVER)
        config.projection = UInt8(SC_CAPABILITY_PROJECTION_EXTEND)
        config.transport = UInt8(SC_CAPABILITY_TRANSPORT_TCP)
        var handle: OpaquePointer?
        try require(sc_capability_negotiation_new_v1(&config, &handle) == SC_OK && handle != nil,
                    "source capability reducer missing")
        guard let handle else { throw CheckError.failed("source handle nil") }
        defer { precondition(sc_capability_negotiation_free_v1(handle) == SC_OK) }
        var hello = event(type: UInt8(SC_CAPABILITY_EVENT_PEER_HELLO), generation: 77)
        let helloEffects = try apply(handle, &hello)
        guard let offer = helloEffects.first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_OFFER)
        }) else { throw CheckError.failed("source offer missing") }
        try receiver.receive(try encode(offer))
        guard let selection else { throw CheckError.failed("receiver selection missing") }
        var selected = try decode(selection)
        let selectedEffects = try apply(handle, &selected)
        guard let commit = selectedEffects.first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_COMMIT)
        }) else { throw CheckError.failed("source commit missing") }
        try receiver.receive(try encode(commit))
        try require(!completed, "receiver completed before selection write")
        selectionCompletion?(true)
        try require(completed, "receiver capability did not complete")
    }

    private static func checkResponderSession() throws {
        let sourceID = "source-1", receiverID = "receiver-1"
        let pairSecret = Data((0..<32).map { UInt8($0 ^ 0xa5) })
        let transport = RuntimeTransport()
        let observations = RuntimeObservations()
        let session = try IPadResponderSession(
            transport: transport, secureStore: RuntimePairStore([sourceID: pairSecret]),
            localPeerID: receiverID, deviceName: "Test iPad",
            screen: .init(width: 2732, height: 2048, scale: 2, maximumRefreshRate: 120),
            approval: { _, _, _ in fatalError("known credential requested approval") })
        session.onState = { observations.states.append($0) }
        session.onVideo = { observations.video.append($0) }
        session.start()

        var sourceScalar = Data(repeating: 0, count: 32); sourceScalar[31] = 3
        var hello = try sourceHello(peerID: sourceID, privateScalar: sourceScalar)
        transport.deliver(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: IPadCoreABI.encodeSessionHello(&hello)))

        let helloAckFrame = try oneFrame(transport.takeSent())
        let helloAck = try IPadCoreABI.decodeSessionHello(helloAckFrame.payload)
        try require(helloAck.kind == UInt32(SC_SESSION_HELLO_KIND_HELLO_ACK_V1),
                    "responder hello ack missing")
        let responderChallenge = withUnsafeBytes(of: helloAck.challenge) { Data($0) }
        try require(responderChallenge.count == 32 && responderChallenge.contains(where: { $0 != 0 }),
                    "responder challenge missing")
        transport.completeNext()

        let sourceChallenge = Data(repeating: 0x6d, count: 32)
        let sourceProof = try IPadCanonicalAuth.createProof(
            secret: pairSecret, nonce: responderChallenge, prover: sourceID, verifier: receiverID)
        let auth = try IPadCanonicalAuth.encode(
            .auth(proof: sourceProof, challenge: sourceChallenge))
        let sourceRecords = try IPadCanonicalRecordRuntime(
            pairSecret: pairSecret, initiatorPeerID: sourceID, responderPeerID: receiverID,
            responderChallenge: responderChallenge, initiatorChallenge: sourceChallenge,
            role: .initiator)
        let source = try sourceCapability(generation: 88)
        defer { precondition(sc_capability_negotiation_free_v1(source) == SC_OK) }
        var offerEvent = event(type: UInt8(SC_CAPABILITY_EVENT_PEER_HELLO), generation: 88)
        let initial = try apply(source, &offerEvent)
        guard let offer = initial.first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_OFFER)
        }) else { throw CheckError.failed("source offer missing") }
        let offerRecord = try sourceRecords.seal(
            channel: 0, flags: 0, plaintext: encode(offer))
        var coalesced = try IPadCoreABI.encodeFrame(channel: 0, flags: 0, payload: auth)
        coalesced.append(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: offerRecord))
        transport.deliver(coalesced)
        try require(!transport.cancelled
            && !observations.states.contains(where: { if case .failed = $0 { true } else { false } }),
                    "coalesced auth/capability transition failed before final ACK completion")
        try require(transport.sent.count == 1,
                    "coalesced capability routed before final ACK completion")
        let authAck = try IPadCanonicalAuth.decode(try oneFrame(transport.takeSent()).payload)
        guard case .authAck(let responderProof) = authAck else {
            throw CheckError.failed("responder auth ack missing")
        }
        try require(try IPadCanonicalAuth.verifyProof(
            responderProof, secret: pairSecret, nonce: sourceChallenge,
            prover: receiverID, verifier: sourceID), "responder proof invalid")
        try require(transport.pendingCompletions == 1
            && !observations.states.contains(where: { if case .ready = $0 { true } else { false } }),
                    "session advanced before final auth ack was sent")
        try require(transport.sent.isEmpty,
                    "coalesced capability selection escaped the final ACK barrier")
        transport.completeNext()
        try require(transport.sent.count == 1 && transport.pendingCompletions == 1,
                    "coalesced capability was not routed after record activation")
        let selectionOuter = try oneFrame(transport.takeSent())
        let selectionPlain = try sourceRecords.open(
            channel: 0, record: selectionOuter.payload).payload
        var selection = try decode(selectionPlain)
        transport.completeNext()
        let selected = try apply(source, &selection)
        guard let commit = selected.first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_COMMIT)
        }) else { throw CheckError.failed("source commit missing") }
        let commitRecord = try sourceRecords.seal(
            channel: 0, flags: 0, plaintext: encode(commit))
        transport.deliver(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: commitRecord))
        try require(observations.states.contains(.ready("Test Mac")), "responder not ready")

        let annexB = Data([0, 0, 0, 1, 0x65, 0x88])
        let sealed = try sourceRecords.seal(channel: 1, flags: 1, plaintext: annexB)
        let videoFrame = try IPadCoreABI.encodeFrame(channel: 1, flags: 0, payload: sealed)
        transport.deliver(videoFrame)
        try require(observations.video.count == 1
            && observations.video[0].payload == annexB
            && observations.video[0].keyframe
            && !observations.video[0].metadataPresent
            && observations.video[0].sourceFrameID == 0
            && observations.video[0].streamEpoch == 0
            && observations.video[0].receiverCompletedAtUS != 0,
                    "record video did not reach decoder callback")
        transport.deliver(videoFrame)
        try require(transport.cancelled
            && observations.states.contains(where: { if case .failed = $0 { true } else { false } }),
                    "replayed record did not fail closed")
    }

    private enum RejectedCoalescedTail: Equatable { case plaintext, badRecord }

    private static func checkResponderCoalescedRejections() throws {
        try checkResponderCoalescedRejection(.plaintext)
        try checkResponderCoalescedRejection(.badRecord)
    }

    private static func checkResponderCoalescedRejection(
        _ tail: RejectedCoalescedTail
    ) throws {
        let sourceID = tail == .plaintext ? "source-plain" : "source-record"
        let receiverID = "receiver-1"
        let pairSecret = Data((0..<32).map { UInt8($0 ^ 0x3c) })
        let transport = RuntimeTransport(), observations = RuntimeObservations()
        let session = try IPadResponderSession(
            transport: transport, secureStore: RuntimePairStore([sourceID: pairSecret]),
            localPeerID: receiverID, deviceName: "Test iPad",
            screen: .init(width: 2048, height: 1536, scale: 2, maximumRefreshRate: 60),
            approval: { _, _, _ in fatalError("known credential requested approval") })
        session.onState = { observations.states.append($0) }
        session.start()
        var scalar = Data(repeating: 0, count: 32); scalar[31] = 7
        var hello = try sourceHello(peerID: sourceID, privateScalar: scalar)
        transport.deliver(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: IPadCoreABI.encodeSessionHello(&hello)))
        let helloAck = try IPadCoreABI.decodeSessionHello(try oneFrame(transport.takeSent()).payload)
        let responderChallenge = withUnsafeBytes(of: helloAck.challenge) { Data($0) }
        transport.completeNext()
        let sourceChallenge = Data(repeating: 0x71, count: 32)
        let proof = try IPadCanonicalAuth.createProof(
            secret: pairSecret, nonce: responderChallenge, prover: sourceID, verifier: receiverID)
        let auth = try IPadCanonicalAuth.encode(.auth(proof: proof, challenge: sourceChallenge))
        let source = try sourceCapability(generation: 89)
        defer { precondition(sc_capability_negotiation_free_v1(source) == SC_OK) }
        var offerEvent = event(type: UInt8(SC_CAPABILITY_EVENT_PEER_HELLO), generation: 89)
        guard let offer = try apply(source, &offerEvent).first(where: {
            $0.effect_type == UInt8(SC_CAPABILITY_EFFECT_SEND_OFFER)
        }) else { throw CheckError.failed("negative source offer missing") }
        let offerPlaintext = try encode(offer)
        var trailing = offerPlaintext
        if tail == .badRecord {
            let records = try IPadCanonicalRecordRuntime(
                pairSecret: pairSecret, initiatorPeerID: sourceID, responderPeerID: receiverID,
                responderChallenge: responderChallenge, initiatorChallenge: sourceChallenge,
                role: .initiator)
            trailing = try records.seal(channel: 0, flags: 0, plaintext: offerPlaintext)
            trailing[trailing.count - 1] ^= 1
        }
        var coalesced = try IPadCoreABI.encodeFrame(channel: 0, flags: 0, payload: auth)
        coalesced.append(try IPadCoreABI.encodeFrame(channel: 0, flags: 0, payload: trailing))
        transport.deliver(coalesced)
        try require(!transport.cancelled && transport.sent.count == 1,
                    "negative coalesced tail bypassed the final ACK boundary")
        _ = transport.takeSent()
        transport.completeNext()
        try require(transport.cancelled && transport.sent.isEmpty
            && observations.states.contains(where: { if case .failed = $0 { true } else { false } }),
                    "coalesced plaintext/bad record did not fail closed before route")
    }

    private static func checkH264Parser() throws {
        let accessUnit = Data([0, 0, 0, 1, 0x67, 0x42, 0, 0x1f,
                               0, 0, 1, 0x68, 0xce, 0x06,
                               0, 0, 0, 1, 0x65, 0x88])
        try require(IPadH264SampleBuilder.splitAnnexB(accessUnit) == [
            [0x67, 0x42, 0, 0x1f], [0x68, 0xce, 0x06], [0x65, 0x88]
        ], "mixed Annex-B start codes were parsed incorrectly")
        try require(IPadH264SampleBuilder.splitAnnexB(Data([0, 0, 0, 1])).isEmpty,
                    "empty Annex-B unit was accepted")
    }

    private static func checkReceiverProgress() throws {
        let progress = try IPadCanonicalReceiverProgress(generation: 7, startedAtUS: 100)
        let access = IPadVideoAccessUnit(
            payload: Data([0, 0, 0, 1, 0x65]), keyframe: true,
            metadataPresent: true, sourceFrameID: 42, streamEpoch: 9,
            receiverCompletedAtUS: 110)
        try require(try progress.receiverCompleted(access), "receiver fact was not tracked")
        try progress.decoderSubmitted(frameID: 42, atUS: 120)
        try progress.decoderOutput(frameID: 42, atUS: 130)
        try progress.renderCalled(frameID: 42, atUS: 140)
        try progress.observationEnded(frameID: 42, atUS: 141)
        let snapshot = try progress.snapshot(atUS: 150)
        try require(snapshot.stageCounts == [1, 1, 1, 1, 0]
            && snapshot.trackedFrames == 0 && snapshot.inFlightFrames == 0,
                    "receiver progress invented presentation or leaked tracking")
        let wire = try IPadCoreABI.encodeReceiverProgress(
            snapshot, sessionGeneration: 7, decoderGeneration: 7)
        var decoded = ScReceiverProgressWireV1()
        decoded.struct_size = UInt32(MemoryLayout<ScReceiverProgressWireV1>.size)
        decoded.api_version = UInt32(SC_API_VERSION_V1)
        let status = wire.withUnsafeBytes {
            sc_receiver_progress_wire_decode_v1(
                $0.bindMemory(to: UInt8.self).baseAddress, $0.count, &decoded)
        }
        try require(status == SC_OK && decoded.session_generation == 7
            && decoded.decoder_generation == 7 && decoded.stage_counts.0 == 1
            && decoded.stage_counts.3 == 1 && decoded.latest_source_frame_ids.3 == 42,
                    "receiver progress feedback did not round trip through Rust")
    }

    private static func checkResponderEnrollment() throws {
        let sourceID = "new-source", receiverID = "receiver-1"
        var sourceScalar = Data(repeating: 0, count: 32); sourceScalar[31] = 4
        let transport = RuntimeTransport(), store = RuntimePairStore([:])
        let observations = RuntimeObservations()
        let session = try IPadResponderSession(
            transport: transport, secureStore: store, localPeerID: receiverID,
            deviceName: "Test iPad",
            screen: .init(width: 2048, height: 1536, scale: 2, maximumRefreshRate: 60),
            approval: { _, _, completion in observations.approvals += 1; completion(true) })
        session.onState = { observations.states.append($0) }
        session.start()
        var hello = try sourceHello(peerID: sourceID, privateScalar: sourceScalar)
        transport.deliver(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: IPadCoreABI.encodeSessionHello(&hello)))
        let ack = try IPadCoreABI.decodeSessionHello(try oneFrame(transport.takeSent()).payload)
        let responderChallenge = withUnsafeBytes(of: ack.challenge) { Data($0) }
        let responderPublic = withUnsafeBytes(of: ack.enrollment_key) { Data($0) }
        guard case .pairSecret(let sealed, let salt, let nonce) = try IPadCanonicalAuth.decode(
            try oneFrame(transport.takeSent()).payload) else {
            throw CheckError.failed("enrollment envelope missing")
        }
        let pairKey = try IPadCanonicalAuth.derivePairKey(
            privateScalar: sourceScalar, peerPublicKey: responderPublic, salt: salt)
        let pairSecret = try IPadCanonicalAuth.openPairSecret(
            sealed: sealed, pairKey: pairKey, nonce: nonce)
        try require(observations.approvals == 1 && ack.needs_pairing == 1,
                    "enrollment was not explicitly approved")
        transport.completeNext(); transport.completeNext()
        let sourceChallenge = Data(repeating: 0x4e, count: 32)
        let proof = try IPadCanonicalAuth.createProof(
            secret: pairSecret, nonce: responderChallenge, prover: sourceID, verifier: receiverID)
        transport.deliver(try IPadCoreABI.encodeFrame(channel: 0, flags: 0, payload:
            IPadCanonicalAuth.encode(.auth(proof: proof, challenge: sourceChallenge))))
        guard case .authAck(let mutual) = try IPadCanonicalAuth.decode(
            try oneFrame(transport.takeSent()).payload) else {
            throw CheckError.failed("enrollment mutual proof missing")
        }
        try require(store.secrets[sourceID] == pairSecret, "approved secret was not persisted")
        try require(try IPadCanonicalAuth.verifyProof(
            mutual, secret: pairSecret, nonce: sourceChallenge,
            prover: receiverID, verifier: sourceID), "enrollment mutual proof invalid")
        transport.completeNext(false)
        try require(transport.cancelled
            && observations.states.contains(where: { if case .failed = $0 { true } else { false } }),
                    "failed final auth write advanced the session")
    }

    private static func checkResponderRejection() throws {
        let transport = RuntimeTransport(), store = RuntimePairStore([:])
        let observations = RuntimeObservations()
        let session = try IPadResponderSession(
            transport: transport, secureStore: store, localPeerID: "receiver-1",
            deviceName: "Test iPad",
            screen: .init(width: 2048, height: 1536, scale: 2, maximumRefreshRate: 60),
            approval: { _, _, completion in observations.approvals += 1; completion(false) })
        session.onState = { observations.states.append($0) }
        session.start()
        var scalar = Data(repeating: 0, count: 32); scalar[31] = 5
        var hello = try sourceHello(peerID: "rejected-source", privateScalar: scalar)
        transport.deliver(try IPadCoreABI.encodeFrame(
            channel: 0, flags: 0, payload: IPadCoreABI.encodeSessionHello(&hello)))
        try require(observations.approvals == 1 && store.secrets.isEmpty && transport.sent.isEmpty,
                    "rejected enrollment performed external work")
        try require(transport.cancelled
            && observations.states.contains(where: { if case .failed = $0 { true } else { false } }),
                    "rejected enrollment did not fail closed")
    }

    private static func sourceHello(
        peerID: String, privateScalar: Data
    ) throws -> ScSessionHelloWireV1 {
        var hello = ScSessionHelloWireV1()
        hello.kind = UInt32(SC_SESSION_HELLO_KIND_HELLO_V1)
        hello.supported_roles = UInt32(SC_SESSION_HELLO_ROLE_SOURCE_V1)
        hello.presence = UInt64(SC_SESSION_HELLO_FIELD_CAPS_V1
            | SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1)
        hello.protocol_version = 2; hello.auth_version = 1; hello.record_version = 1
        hello.capability_version = 1; hello.frame_meta_version = 2
        hello.desired_role = UInt32(SC_SESSION_HELLO_ROLE_SOURCE_V1)
        hello.projection = UInt32(SC_SESSION_HELLO_PROJECTION_EXTEND_V1)
        hello.codecs = UInt32(SC_SESSION_HELLO_CODEC_H264_V1)
        setText("mac", into: &hello.legacy_role); setText(peerID, into: &hello.peer_id)
        setText("macos", into: &hello.platform); setText("Test Mac", into: &hello.device_name)
        copy(try IPadCanonicalAuth.publicKey(privateScalar: privateScalar),
             into: &hello.enrollment_key)
        return hello
    }

    private static func sourceCapability(generation: UInt64) throws -> OpaquePointer {
        var config = ScCapabilityConfigV1()
        config.struct_size = UInt32(MemoryLayout<ScCapabilityConfigV1>.size)
        config.api_version = UInt32(SC_API_VERSION_V1); config.generation = generation
        config.authorized_capabilities = (UInt64(1) << 0) | (UInt64(1) << 8) | (UInt64(1) << 16)
        config.side = UInt8(SC_CAPABILITY_SIDE_OFFERER); config.local_role = UInt8(SC_CAPABILITY_ROLE_HOST)
        config.desired_peer_role = UInt8(SC_CAPABILITY_ROLE_RECEIVER)
        config.projection = UInt8(SC_CAPABILITY_PROJECTION_EXTEND)
        config.transport = UInt8(SC_CAPABILITY_TRANSPORT_TCP)
        var handle: OpaquePointer?
        try require(sc_capability_negotiation_new_v1(&config, &handle) == SC_OK && handle != nil,
                    "source capability reducer missing")
        return handle!
    }

    private static func oneFrame(_ data: Data) throws -> IPadCanonicalFrame {
        let frames = try IPadCanonicalFrameDecoder().push(data)
        try require(frames.count == 1 && frames[0].channel == 0, "outbound control frame malformed")
        return frames[0]
    }

    private static func setText(_ source: String, into value: inout ScSessionHelloTextV1) {
        let bytes = Data(source.utf8); value.length = UInt32(bytes.count); copy(bytes, into: &value.bytes)
    }

    private static func copy<T>(_ source: Data, into value: inout T) {
        withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: source) }
    }

    private static func event(type: UInt8, generation: UInt64) -> ScCapabilityEventV1 {
        var value = ScCapabilityEventV1()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.generation = generation; value.negotiation_version = 1
        value.event_type = type; value.has_negotiation_version = 1
        return value
    }

    private static func apply(
        _ handle: OpaquePointer, _ event: inout ScCapabilityEventV1
    ) throws -> [ScCapabilityEffectV1] {
        var output = Array(repeating: ScCapabilityEffectV1(), count: 3), count = 0
        let status = output.withUnsafeMutableBufferPointer {
            sc_capability_negotiation_apply_v1(handle, &event, $0.baseAddress, $0.count, &count)
        }
        try require(status == SC_OK && count <= output.count, "capability apply failed")
        return Array(output.prefix(count))
    }

    private static func encode(_ effect: ScCapabilityEffectV1) throws -> Data {
        var value = event(type: effect.effect_type + 1, generation: effect.generation)
        value.capabilities = effect.capabilities; value.negotiation_version = effect.negotiation_version
        value.offerer_role = effect.offerer_role; value.selector_role = effect.selector_role
        value.projection = effect.projection; value.transport = effect.transport
        var needed = 0
        try require(sc_capability_wire_encode_v1(&value, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
                    "capability size query failed")
        var output = Data(count: needed), written = needed
        let status = output.withUnsafeMutableBytes {
            sc_capability_wire_encode_v1(&value, $0.bindMemory(to: UInt8.self).baseAddress,
                                         $0.count, &written)
        }
        try require(status == SC_OK && written == needed, "capability encode failed")
        return output
    }

    private static func decode(_ data: Data) throws -> ScCapabilityEventV1 {
        var value = ScCapabilityEventV1()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityEventV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = data.withUnsafeBytes {
            sc_capability_wire_decode_v1($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &value)
        }
        try require(status == SC_OK, "capability decode failed")
        return value
    }
}
