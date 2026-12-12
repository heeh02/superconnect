#if SC_RUST_SESSION_TESTS
import Foundation
import XCTest
@testable import SuperconnectCore
import SuperconnectCoreFFI

final class RustInitiatorSessionDriverTests: XCTestCase {
    private final class ManualTimer: SessionTimerDriving {
        var armed: UInt64?
        var acknowledgements = 0
        func helloAcknowledged() { acknowledgements += 1 }
        var cancelled = [UInt64]()
        var fire: ((UInt64) -> Void)?
        func arm(token: UInt64, fire: @escaping (UInt64) -> Void) {
            armed = token; self.fire = fire
        }
        func cancel(token: UInt64) { cancelled.append(token) }
    }

    private final class Crypto: SessionAuthCryptography {
        let backend = SessionAuthBackend.compatibility
        var verifies = 0
        let proof = Data(repeating: 0x44, count: 32)
        func validatePeerID(_ peerID: String) throws {
            guard !peerID.isEmpty else { throw SessionAuthCryptoError.invalidPeerID }
        }
        func publicKey(privateScalar: Data) throws -> Data {
            Data([4]) + Data(repeating: 1, count: 64)
        }
        func createProof(secret: Data, direction: SessionAuthProofDirection) throws -> Data { proof }
        func verifyProof(_ proof: Data, secret: Data, direction: SessionAuthProofDirection) throws {
            verifies += 1
            guard proof == self.proof else { throw SessionAuthCryptoError.authenticationFailed }
        }
        func derivePairKey(privateScalar: Data, peerPublicKey: Data, salt: Data) throws -> Data {
            Data(repeating: 2, count: 32)
        }
        func sealPairSecret(_ secret: Data, pairKey: Data, nonce: Data) throws -> Data { Data() }
        func openPairSecret(_ sealedSecret: Data, pairKey: Data, nonce: Data) throws -> Data {
            Data(repeating: 3, count: 32)
        }
    }

    func testTrustedDuplicateStaleTimerAndTerminalAreIdempotent() throws {
        let timer = ManualTimer()
        let driver = try RustInitiatorSessionDriver(
            localPeerID: "mac", localRole: .source, trustedLocal: true,
            store: nil, crypto: Crypto(), timer: timer)
        var opens = 0, hellos = 0, ready = 0, closed = 0, stops = 0
        driver.openTransport = { opens += 1 }
        driver.stopTransport = { stops += 1 }
        driver.sendHello = { _ in hellos += 1 }
        driver.notifyReady = { ready += 1 }
        driver.notifyClosed = { closed += 1 }

        driver.start(); driver.transportReady()
        let token = try XCTUnwrap(timer.armed)
        XCTAssertEqual(opens, 1)
        XCTAssertEqual(hellos, 1)
        let ack = { driver.receiveHelloAck(peer: "pad", authVersion: nil, recordVersion: nil,
            challenge: nil,
            enrollment: false, peerEnrollmentKey: nil,
            commit: { driver.capabilityCommitCompleted(true) }) }
        ack(); ack()
        XCTAssertEqual(ready, 1)
        XCTAssertEqual(timer.cancelled, [token])
        driver.fireTimerForTesting(token &+ 1)
        driver.fireTimerForTesting(token)
        XCTAssertEqual(ready, 1)
        driver.transportClosed(); driver.transportClosed()
        XCTAssertEqual(closed, 1)
        XCTAssertEqual(stops, 0)
    }

    func testKnownSecretDuplicateAuthAckConnectsOnce() throws {
        let crypto = Crypto()
        let store = InMemoryPairSecretStore()
        XCTAssertEqual(
            store.storeIfAbsent(Data(repeating: 9, count: 32), for: "pad"),
            .inserted
        )
        let timer = ManualTimer()
        let driver = try RustInitiatorSessionDriver(
            localPeerID: "mac", localRole: .source, trustedLocal: false,
            store: store, crypto: crypto, timer: timer)
        XCTAssertEqual(DispatchSessionTimerDriver.openingSeconds, 85)
        XCTAssertEqual(DispatchSessionTimerDriver.proofSeconds, 10)
        var sentAuth: (Data, Data)?
        var ready = 0
        driver.openTransport = {}
        driver.sendHello = { _ in }
        driver.sendAuth = { sentAuth = ($0, $1) }
        driver.notifyReady = { ready += 1 }
        driver.start(); driver.transportReady()
        XCTAssertEqual(timer.acknowledgements, 0)
        var recordsActiveAtCapabilityCommit = false
        driver.receiveHelloAck(
            peer: "pad", authVersion: 1, recordVersion: 1,
            challenge: Data(repeating: 8, count: 32),
            enrollment: false, peerEnrollmentKey: nil,
            commit: {
                recordsActiveAtCapabilityCommit = driver.hasAuthenticatedRecords()
                driver.capabilityCommitCompleted(true)
            })
        XCTAssertNotNil(sentAuth)
        XCTAssertEqual(timer.acknowledgements, 1)
        driver.receiveAuthAck(proof: crypto.proof)
        driver.receiveAuthAck(proof: crypto.proof)
        XCTAssertEqual(crypto.verifies, 1)
        XCTAssertEqual(ready, 1)
        XCTAssertTrue(recordsActiveAtCapabilityCommit)
        XCTAssertTrue(driver.hasAuthenticatedRecords())

        let control = Data(#"{"type":"ping","seq":7,"t0":42}"#.utf8)
        let peerRecords = try PortableRecordRuntime(
            pairSecret: Data(repeating: 9, count: 32),
            initiatorPeerID: "mac", responderPeerID: "pad",
            responderChallenge: Data(repeating: 8, count: 32),
            initiatorChallenge: try XCTUnwrap(sentAuth).1,
            sealDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR),
            openDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER))
        let record = try peerRecords.seal(
            channel: Channel.control.rawValue, flags: 0, plaintext: control)
        let inbound = FrameCodec.encode(channel: Channel.control.rawValue, flags: 0, payload: record)
        let opened = try XCTUnwrap(driver.receiveBytes(inbound))
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(opened[0].frame.payload, control)
        XCTAssertEqual(opened[0].control?.kind, UInt32(SC_CONTROL_KIND_PING_V1))

        let plaintext = FrameCodec.encode(
            channel: Channel.control.rawValue, flags: 0, payload: control)
        XCTAssertNil(driver.receiveBytes(plaintext))
        XCTAssertEqual(driver.phaseForTesting(), .fatal)
    }

    func testCoalescedAuthAckAndRecordCrossStateBarrierOneAtATime() throws {
        let crypto = Crypto()
        let store = InMemoryPairSecretStore()
        let secret = Data(repeating: 9, count: 32)
        XCTAssertEqual(store.storeIfAbsent(secret, for: "pad"), .inserted)
        let timer = ManualTimer()
        let driver = try RustInitiatorSessionDriver(
            localPeerID: "mac", localRole: .source, trustedLocal: false,
            store: store, crypto: crypto, timer: timer)
        var sentAuth: (proof: Data, challenge: Data)?
        driver.openTransport = {}
        driver.sendHello = { _ in }
        driver.sendAuth = { sentAuth = ($0, $1) }
        driver.start(); driver.transportReady()

        let responderChallenge = Data(repeating: 8, count: 32)
        driver.receiveHelloAck(
            peer: "pad", authVersion: 1, recordVersion: 1,
            challenge: responderChallenge,
            enrollment: false, peerEnrollmentKey: nil,
            commit: {}
        )
        let localChallenge = try XCTUnwrap(sentAuth?.challenge)
        let peerRecords = try PortableRecordRuntime(
            pairSecret: secret,
            initiatorPeerID: "mac", responderPeerID: "pad",
            responderChallenge: responderChallenge,
            initiatorChallenge: localChallenge,
            sealDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR),
            openDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER))
        let laterControl = Data(#"{"type":"ping","seq":17,"t0":99}"#.utf8)
        let record = try peerRecords.seal(
            channel: Channel.control.rawValue, flags: 0, plaintext: laterControl)
        let authAckPayload = try PortableAuthWireCodec.encode(.authAck(proof: crypto.proof))
        let coalesced = FrameCodec.encode(channel: Channel.control, payload: authAckPayload)
            + FrameCodec.encode(channel: Channel.control.rawValue, flags: 0, payload: record)

        let first = try XCTUnwrap(driver.receiveBytes(coalesced))
        XCTAssertEqual(first.count, 1, "one socket read must expose only the transition frame")
        XCTAssertEqual(first[0].control?.kind, UInt32(SC_CONTROL_KIND_AUTH_ACK_V1))
        XCTAssertFalse(driver.hasAuthenticatedRecords(), "record activation follows typed auth completion")

        // This is the typed effect completion that establishes the state barrier. Only then may
        // the platform ask Core to expose bytes coalesced after auth_ack.
        driver.receiveAuthAck(proof: crypto.proof)
        XCTAssertTrue(driver.hasAuthenticatedRecords())
        let second = try XCTUnwrap(driver.receiveBufferedBytes())
        XCTAssertEqual(second.count, 1, "push(NULL, 0) must expose the buffered record once")
        XCTAssertEqual(second[0].frame.payload, laterControl)
        XCTAssertEqual(second[0].control?.kind, UInt32(SC_CONTROL_KIND_PING_V1))
        XCTAssertEqual(driver.receiveBufferedBytes(), [])
    }

    func testRoleMismatchAndTransportFailureAreTerminalOnce() throws {
        let driver = try RustInitiatorSessionDriver(
            localPeerID: "mac", localRole: .source, trustedLocal: true,
            store: nil, crypto: Crypto(), timer: ManualTimer())
        var errors = [String](), stops = 0
        driver.openTransport = {}
        driver.stopTransport = { stops += 1 }
        driver.sendHello = { _ in }
        driver.notifyError = { errors.append($0) }
        driver.start(); driver.transportReady()
        driver.receiveHelloAck(peer: "pad", authVersion: nil, recordVersion: nil, challenge: nil,
            enrollment: false, peerEnrollmentKey: nil,
            commit: { driver.capabilityCommitCompleted(false) })
        driver.transportFailed("late")
        XCTAssertEqual(errors, ["role_negotiation_failed"])
        XCTAssertEqual(stops, 1)
        XCTAssertEqual(driver.phaseForTesting(), .fatal)
    }

    func testKnownCredentialArtifactIsZeroedBeforeTerminalDisposal() throws {
        let crypto = Crypto()
        let store = InMemoryPairSecretStore()
        let secret = Data(repeating: 0xa7, count: 32)
        XCTAssertEqual(store.storeIfAbsent(secret, for: "pad"), .inserted)
        let driver = try RustInitiatorSessionDriver(
            localPeerID: "mac", localRole: .source, trustedLocal: false,
            store: store, crypto: crypto, timer: ManualTimer())
        var cleanup: [UInt64: Bool] = [:]
        driver.artifactCleanupProbeForTesting = { cleanup[$0] = $1 }
        driver.openTransport = {}
        driver.sendHello = { _ in }
        driver.sendAuth = { _, _ in }
        driver.start(); driver.transportReady()
        driver.receiveHelloAck(
            peer: "pad", authVersion: 1, recordVersion: 1,
            challenge: Data(repeating: 0xb8, count: 32),
            enrollment: false, peerEnrollmentKey: nil,
            commit: {}
        )
        driver.receiveAuthAck(proof: crypto.proof)

        driver.transportFailed("terminal cleanup probe")

        XCTAssertEqual(driver.phaseForTesting(), .fatal)
        XCTAssertEqual(cleanup[101], true,
            "the known credential artifact must be observed through the real terminal cleanup")
    }
}
#endif
