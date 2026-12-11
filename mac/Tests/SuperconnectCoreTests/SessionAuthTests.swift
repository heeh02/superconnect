import XCTest
@testable import SuperconnectCore
import SuperconnectCoreFFI

/// Regression tests for the SC-AUTH-v1 CLIENT (Mac) fail-closed posture (audit H4). The Mac must NOT
/// connect to a WIRELESS peer that sends no challenge, and must NOT silently re-enroll over a secret it
/// already holds. Driven through a mock transport (no network).
final class SessionAuthTests: XCTestCase {
    private static let localIdentity = try! PortableSessionIdentity("mac-auth-tests")

    private final class RecordingAuthCryptography: SessionAuthCryptography {
        let backend = SessionAuthBackend.compatibility
        private(set) var validatedPeerIDs = [String]()
        private(set) var publicKeyInputs = [Data]()
        private(set) var createdDirections = [SessionAuthProofDirection]()
        private(set) var verifiedDirections = [SessionAuthProofDirection]()
        private(set) var derivedInputs = [(privateScalar: Data, peerPublicKey: Data, salt: Data)]()
        private(set) var openedInputs = [(sealedSecret: Data, pairKey: Data, nonce: Data)]()
        let proof = Data(repeating: 0xA5, count: 32)

        func validatePeerID(_ peerID: String) throws { validatedPeerIDs.append(peerID) }
        func publicKey(privateScalar: Data) throws -> Data {
            publicKeyInputs.append(privateScalar)
            return Data([0x04]) + Data(repeating: 0, count: 64)
        }
        func createProof(secret: Data, direction: SessionAuthProofDirection) throws -> Data {
            createdDirections.append(direction)
            return proof
        }
        func verifyProof(_ proof: Data, secret: Data, direction: SessionAuthProofDirection) throws {
            verifiedDirections.append(direction)
            guard proof == self.proof else { throw SessionAuthCryptoError.authenticationFailed }
        }
        func derivePairKey(privateScalar: Data, peerPublicKey: Data, salt: Data) throws -> Data {
            derivedInputs.append((privateScalar, peerPublicKey, salt))
            return Data(repeating: 0xB6, count: 32)
        }
        func sealPairSecret(_ secret: Data, pairKey: Data, nonce: Data) throws -> Data {
            Data(repeating: 0xC7, count: 48)
        }
        func openPairSecret(_ sealedSecret: Data, pairKey: Data, nonce: Data) throws -> Data {
            openedInputs.append((sealedSecret, pairKey, nonce))
            return Data(repeating: 0xD8, count: 32)
        }
    }

    private final class MockTransport: Transport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        private(set) var sent: [Data] = []
        func start() { onStateChange?(.ready) }   // → Session.sendHello
        func send(_ data: Data) { sent.append(data) }
        func stop() {}
        func feed(_ object: [String: Any]) {
            let payload = try! JSONSerialization.data(withJSONObject: object)
            onReceive?(FrameCodec.encode(channel: .control, payload: payload))
        }
        func feedRaw(_ data: Data) { onReceive?(data) }
    }

    /// FAIL-OPEN guard: a wireless dial (peerIsLoopback=false) that receives hello_ack with authVersion
    /// but NO nonce must REFUSE (auth_required) and never fire onConnected.
    func testWirelessNoChallengeFailsClosed() {
        let t = MockTransport()
        let s = Session(
            transport: t, role: "mac", localIdentity: Self.localIdentity,
            secretStore: InMemoryPairSecretStore()
        )
        s.peerIsLoopback = false   // wireless
        var connected = false; var error: String?
        s.onConnected = { connected = true }
        s.onError = { error = $0 }
        s.start()
        t.feed(["type": "hello_ack", "authVersion": 1, "recordVersion": 1,
                "peerId": "tablet-1"])   // no nonce
        XCTAssertFalse(connected, "a wireless peer that sent no challenge must NOT connect")
        XCTAssertTrue(error?.contains("auth_required") ?? false, "should fail closed: \(error ?? "nil")")

        // The real Session consumes direction-typed auth requests. Neither Session nor a platform
        // adapter reconstructs or parses an arbitrary context string.
        let authenticatedTransport = MockTransport()
        let crypto = RecordingAuthCryptography()
        let store = InMemoryPairSecretStore()
        XCTAssertEqual(
            store.storeIfAbsent(Data(repeating: 7, count: 32), for: "tablet-typed"),
            .inserted
        )
        let authenticated = Session(
            transport: authenticatedTransport,
            role: "mac",
            localIdentity: Self.localIdentity,
            secretStore: store,
            authCryptography: crypto
        )
        authenticated.peerIsLoopback = false
        var authenticatedCount = 0
        authenticated.onConnected = { authenticatedCount += 1 }
        authenticated.start()
        XCTAssertEqual(crypto.publicKeyInputs.count, 1)
        let tabletNonce = Data(repeating: 3, count: 32)
        authenticatedTransport.feed([
            "type": "hello_ack", "authVersion": 1, "recordVersion": 1,
            "peerId": "tablet-typed",
            "nonce": tabletNonce.base64EncodedString(), "needsPairing": false,
        ])
        XCTAssertEqual(crypto.validatedPeerIDs, [Self.localIdentity.rawValue, "tablet-typed"])
        XCTAssertEqual(crypto.createdDirections, [.macToTablet(
            macPeerID: Self.localIdentity.rawValue,
            tabletPeerID: "tablet-typed",
            tabletNonce: tabletNonce
        )])

        let authObject = authenticatedTransport.sent.compactMap(Self.controlObject).last
        XCTAssertEqual(authObject?["type"] as? String, "auth")
        XCTAssertEqual(authObject?["proof"] as? String, crypto.proof.base64EncodedString())
        let macNonce = Data(base64Encoded: authObject?["macNonce"] as? String ?? "")!
        authenticatedTransport.feed([
            "type": "auth_ack", "proof": crypto.proof.base64EncodedString(),
        ])
        XCTAssertEqual(crypto.verifiedDirections, [.tabletToMac(
            macPeerID: Self.localIdentity.rawValue,
            tabletPeerID: "tablet-typed",
            macNonce: macNonce
        )])
        XCTAssertEqual(authenticatedCount, 1)
    }

    private static func controlObject(_ frame: Data) -> [String: Any]? {
        guard let decoded = try? FrameDecoder().push(frame),
              let payload = decoded.first?.payload else { return nil }
        return try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
    }

    /// The wired/loopback exemption is a CLIENT fact: peerIsLoopback=true + nonce-less hello_ack connects.
    func testLoopbackNoChallengeConnects() {
        let t = MockTransport()
        let s = Session(
            transport: t, role: "mac", localIdentity: Self.localIdentity,
            secretStore: InMemoryPairSecretStore()
        )
        s.peerIsLoopback = true   // wired hdc
        var connectedCount = 0
        s.onConnected = { connectedCount += 1 }
        s.onError = { _ in }
        s.start()
        t.feed(["type": "hello_ack", "authVersion": 1, "peerId": "tablet-1"])
        t.feed(["type": "hello_ack", "authVersion": 1, "peerId": "tablet-1"])
        XCTAssertEqual(connectedCount, 1,
                       "duplicate hello_ack must not build a second media pipeline")
    }

    func testCoalescedAuthAckAndEncryptedControlAdvanceAfterTypedCompletion() throws {
        let transport = MockTransport()
        let crypto = RecordingAuthCryptography()
        let store = InMemoryPairSecretStore()
        let secret = Data(repeating: 7, count: 32)
        XCTAssertEqual(store.storeIfAbsent(secret, for: "tablet-coalesced"), .inserted)
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            secretStore: store,
            authCryptography: crypto
        )
        session.peerIsLoopback = false
        var errors = [String]()
        var updates = [[String: Any]]()
        session.onError = { errors.append($0) }
        session.onCapsUpdate = { updates.append($0) }
        session.start()
        let responderChallenge = Data(repeating: 3, count: 32)
        transport.feed([
            "type": "hello_ack", "authVersion": 1, "recordVersion": 1,
            "peerId": "tablet-coalesced", "nonce": responderChallenge.base64EncodedString(),
            "needsPairing": false,
        ])
        let authObject = try XCTUnwrap(transport.sent.compactMap(Self.controlObject).last)
        let initiatorChallenge = try XCTUnwrap(
            Data(base64Encoded: try XCTUnwrap(authObject["macNonce"] as? String)))
        let peerRecords = try PortableRecordRuntime(
            pairSecret: secret,
            initiatorPeerID: Self.localIdentity.rawValue,
            responderPeerID: "tablet-coalesced",
            responderChallenge: responderChallenge,
            initiatorChallenge: initiatorChallenge,
            sealDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR),
            openDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER))
        let laterControl = Data(#"{"type":"caps_update","caps":{"codecs":["h264"],"screenWidth":1920,"screenHeight":1080}}"#.utf8)
        let record = try peerRecords.seal(
            channel: Channel.control.rawValue, flags: 0, plaintext: laterControl)
        let authAck = try PortableAuthWireCodec.encode(.authAck(proof: crypto.proof))
        let coalesced = FrameCodec.encode(channel: .control, payload: authAck)
            + FrameCodec.encode(channel: Channel.control.rawValue, flags: 0, payload: record)

        // The auth_ack is the transition frame. Session must route it, complete Rust's record
        // activation and only then ask Core with push(NULL, 0) for the coalesced encrypted control.
        transport.feedRaw(coalesced)

        XCTAssertTrue(session.hasAuthenticatedRecords)
        XCTAssertFalse(errors.contains { $0.contains("SC-RECORD-v1") })
        XCTAssertEqual(updates.count, 1,
                       "the encrypted control after auth_ack must be routed in the same socket read")
        XCTAssertEqual(updates.first?["screenWidth"] as? UInt32, 1920)
    }

    /// Loopback exemption holds even for a PRE-H4 tablet (hello_ack omits authVersion entirely): a wired
    /// USB dial is the physical trust anchor, so the Mac must connect regardless of what the tablet
    /// advertises. Regression for the live bug where a wired connect failed "tablet needs update" because
    /// the missing-authVersion refusal was checked before the loopback exemption.
    func testLoopbackConnectsEvenWithoutAuthVersion() {
        let t = MockTransport()
        let s = Session(
            transport: t, role: "mac", localIdentity: Self.localIdentity,
            secretStore: InMemoryPairSecretStore()
        )
        s.peerIsLoopback = true   // wired hdc
        var connected = false
        s.onConnected = { connected = true }
        s.onError = { _ in }
        s.start()
        t.feed(["type": "hello_ack", "peerId": "tablet-1"])   // NO authVersion, NO nonce (pre-H4 / exempt)
        XCTAssertTrue(connected, "a loopback (USB) dial connects even when the tablet omits authVersion")
    }

    /// Un-upgraded peer (no authVersion) is refused even on a wireless dial — never peerId-trust fallback.
    func testMissingAuthVersionFailsClosed() {
        let t = MockTransport()
        let s = Session(
            transport: t, role: "mac", localIdentity: Self.localIdentity,
            secretStore: InMemoryPairSecretStore()
        )
        s.peerIsLoopback = false
        var connected = false; var error: String?
        s.onConnected = { connected = true }
        s.onError = { error = $0 }
        s.start()
        t.feed(["type": "hello_ack", "recordVersion": 1,
                "peerId": "tablet-1"])   // no authVersion, no nonce
        XCTAssertFalse(connected)
        XCTAssertTrue(error?.contains("auth_required") ?? false)
    }

    /// SECRET-OVERWRITE guard: if we already hold a secret for the tablet, an unsolicited needsPairing
    /// (re-enroll) must FAIL CLOSED rather than clobber the stored secret.
    func testUnsolicitedReEnrollOverKnownSecretFailsClosed() {
        let t = MockTransport()
        let store = InMemoryPairSecretStore()
        XCTAssertEqual(
            store.storeIfAbsent(Data(repeating: 7, count: 32), for: "tablet-1"),
            .inserted
        )
        let s = Session(
            transport: t, role: "mac", localIdentity: Self.localIdentity,
            secretStore: store
        )
        s.peerIsLoopback = false
        var connected = false; var error: String?
        s.onConnected = { connected = true }
        s.onError = { error = $0 }
        s.start()
        t.feed(["type": "hello_ack", "authVersion": 1, "recordVersion": 1,
                "peerId": "tablet-1",
                "nonce": Data(repeating: 1, count: 32).base64EncodedString(),
                "needsPairing": true,
                "ephPub": Data(repeating: 4, count: 65).base64EncodedString()])
        XCTAssertFalse(connected, "must not enroll over an existing secret")
        XCTAssertTrue(error?.contains("auth_failed") ?? false, "should fail closed: \(error ?? "nil")")
        XCTAssertEqual(store.secret(for: "tablet-1"), Data(repeating: 7, count: 32), "stored secret must be untouched")

        // A genuine first enrollment routes public-key derivation, ECDH/HKDF and authenticated open
        // through the same typed seam before the 32-byte result reaches the platform store.
        let enrollmentTransport = MockTransport()
        let crypto = RecordingAuthCryptography()
        let enrollmentStore = InMemoryPairSecretStore()
        let enrollment = Session(
            transport: enrollmentTransport,
            role: "mac",
            localIdentity: Self.localIdentity,
            secretStore: enrollmentStore,
            authCryptography: crypto
        )
        enrollment.start()
        let tabletPublic = Data([0x04]) + Data(repeating: 9, count: 64)
        let tabletNonce = Data(repeating: 2, count: 32)
        enrollmentTransport.feed([
            "type": "hello_ack", "authVersion": 1, "recordVersion": 1,
            "peerId": "tablet-new",
            "nonce": tabletNonce.base64EncodedString(), "needsPairing": true,
            "ephPub": tabletPublic.base64EncodedString(),
        ])
        let sealed = Data(repeating: 4, count: 48)
        let salt = Data(repeating: 5, count: 16)
        let aeadNonce = Data(repeating: 6, count: 12)
        enrollmentTransport.feed([
            "type": "pair_secret", "encSecret": sealed.base64EncodedString(),
            "salt": salt.base64EncodedString(), "aeadNonce": aeadNonce.base64EncodedString(),
        ])
        XCTAssertEqual(crypto.derivedInputs.count, 1)
        XCTAssertEqual(crypto.derivedInputs[0].peerPublicKey, tabletPublic)
        XCTAssertEqual(crypto.derivedInputs[0].salt, salt)
        XCTAssertEqual(crypto.openedInputs.count, 1)
        XCTAssertEqual(crypto.openedInputs[0].sealedSecret, sealed)
        XCTAssertEqual(crypto.openedInputs[0].pairKey, Data(repeating: 0xB6, count: 32))
        XCTAssertEqual(crypto.openedInputs[0].nonce, aeadNonce)
        if Session.usesRustSessionLifecycle {
            XCTAssertNil(enrollmentStore.secret(for: "tablet-new"),
                         "Rust session must defer store until the tablet mutual proof succeeds")
            enrollmentTransport.feed([
                "type": "auth_ack", "proof": crypto.proof.base64EncodedString(),
            ])
        }
        XCTAssertEqual(enrollmentStore.secret(for: "tablet-new"), Data(repeating: 0xD8, count: 32))
    }
}
