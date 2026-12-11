import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderSessionDriverTests: XCTestCase {
    private struct Harness {
        let log = ResponderDriverTestLog()
        let transport: FakeResponderTransport
        let timer = FakeResponderTimer()
        let store = FakeResponderCredentialStore()
        let approval = FakeResponderApproval()
        let crypto = FakeResponderCrypto()
        let admission: FakeResponderAdmission
        let capability = FakeResponderCapability()
        let observer = FakeResponderObserver()
        let driver: MacPrivateResponderSessionDriver

        init(origin: PortableSessionOrigin = .trustedLocal) throws {
            transport = FakeResponderTransport(log: log)
            admission = FakeResponderAdmission(log: log)
            driver = try MacPrivateResponderSessionDriver(
                configuration: PortableSessionConfiguration(
                    generation: PortableSessionGeneration(rawValue: 41)!,
                    firstOperationID: PortableSessionOperationID(rawValue: 100)!,
                    localEnrollmentKey: PortableSessionArtifactID(rawValue: 60)!,
                    side: .responder,
                    mediaRole: .receiver,
                    origin: origin,
                    localIdentity: try PortableSessionIdentity("mac-sink")
                ),
                transport: transport,
                timer: timer,
                credentialStore: store,
                approval: approval,
                cryptography: crypto,
                admission: admission,
                capability: capability,
                observer: observer
            )
        }

        func startAndHello() {
            driver.start()
            driver.receiveHello(
                peer: "pad-host",
                authVersion: nil,
                peerEnrollmentPublicKey: nil
            )
        }
    }

    func testTrustedLocalClaimsBeforeFinalAckAndBecomesReadyOnce() throws {
        try requireCore()
        let h = try Harness()
        h.startAndHello()

        XCTAssertEqual(h.driver.phase(), .ready)
        XCTAssertEqual(h.observer.ready, 1)
        XCTAssertEqual(h.admission.claims.count, 1)
        XCTAssertEqual(h.transport.finalHelloAcks.count, 1)
        XCTAssertLessThan(
            try XCTUnwrap(h.log.entries.firstIndex(of: "claim")),
            try XCTUnwrap(h.log.entries.firstIndex(of: "finalHelloAck"))
        )

        h.driver.receiveHello(
            peer: "pad-host", authVersion: nil, peerEnrollmentPublicKey: nil
        )
        XCTAssertEqual(h.observer.ready, 1)
        XCTAssertEqual(h.transport.finalHelloAcks.count, 1)
    }

    func testKnownSecretMutualAuthenticationUsesResponderEffects() throws {
        try requireCore()
        let h = try Harness(origin: .mutualAuthenticationRequired)
        h.store.read = .present(Data(repeating: 0x22, count: 32))
        h.driver.start()
        h.driver.receiveHello(
            peer: "pad-host", authVersion: 1, recordVersion: 1,
            peerEnrollmentPublicKey: nil
        )
        XCTAssertEqual(h.transport.helloAcks.count, 1)
        XCTAssertEqual(h.transport.helloAcks[0].challenge, h.crypto.challenge)

        h.driver.receivePeerAuth(
            proof: h.crypto.proof,
            peerChallenge: Data(repeating: 0x33, count: 32)
        )
        XCTAssertEqual(h.transport.finalAuthAcks.map(\.proof), [h.crypto.mutualProof])
        XCTAssertLessThan(
            try XCTUnwrap(h.log.entries.firstIndex(of: "claim")),
            try XCTUnwrap(h.log.entries.firstIndex(of: "finalAuthAck"))
        )
        XCTAssertEqual(h.driver.phase(), .ready)
        XCTAssertEqual(h.store.writes.count, 0)
        XCTAssertEqual(h.observer.ready, 1)
        XCTAssertTrue(h.observer.cachedCredentialPeers.isEmpty)
        XCTAssertTrue(try h.driver.secureSnapshot().recordsActive)
        XCTAssertEqual(try h.driver.secureSnapshot().sessionPhase, .ready)
        XCTAssertNoThrow(try h.driver.sealFrame(channel: 0, flags: 0, plaintext: Data("ok".utf8)))
    }

    func testCachedCredentialCloseBeforeReadyReportsExactPeerOnce() throws {
        try requireCore()
        let h = try Harness(origin: .mutualAuthenticationRequired)
        h.store.read = .present(Data(repeating: 0x22, count: 32))
        h.driver.start()
        h.driver.receiveHello(
            peer: "android-peer-7c5b",
            authVersion: 1,
            recordVersion: 1,
            peerEnrollmentPublicKey: nil
        )

        XCTAssertEqual(h.driver.phase(), .mutualAuth)
        h.driver.transportClosed()
        h.driver.transportClosed()

        XCTAssertEqual(h.observer.cachedCredentialPeers, ["android-peer-7c5b"])
        XCTAssertEqual(h.observer.closed, 1)
        XCTAssertEqual(h.observer.ready, 0)
    }

    func testMissingCredentialCloseDoesNotOfferCachedRecovery() throws {
        try requireCore()
        let h = try Harness(origin: .mutualAuthenticationRequired)
        h.store.read = .missing
        let peerKey = Data([4]) + Data(repeating: 0x12, count: 64)
        h.driver.start()
        h.driver.receiveHello(
            peer: "android-peer-7c5b",
            authVersion: 1,
            recordVersion: 1,
            peerEnrollmentPublicKey: peerKey
        )

        h.driver.transportClosed()

        XCTAssertTrue(h.observer.cachedCredentialPeers.isEmpty)
    }

    func testAuthenticatedCachedSessionDoesNotOfferForgetBeforeReady() throws {
        try requireCore()
        let h = try Harness(origin: .mutualAuthenticationRequired)
        h.store.read = .present(Data(repeating: 0x22, count: 32))
        h.capability.autoComplete = false
        h.driver.start()
        h.driver.receiveHello(
            peer: "android-peer-authenticated",
            authVersion: 1,
            recordVersion: 1,
            peerEnrollmentPublicKey: nil
        )
        h.driver.receivePeerAuth(
            proof: h.crypto.proof,
            peerChallenge: Data(repeating: 0x33, count: 32)
        )
        XCTAssertEqual(h.driver.phase(), .capabilityCommit)
        XCTAssertEqual(h.observer.ready, 0)

        h.driver.transportClosed()

        XCTAssertTrue(h.observer.cachedCredentialPeers.isEmpty)
    }

    func testEnrollmentApprovesPreparesAndPersistsBeforeFinalAck() throws {
        try requireCore()
        let h = try Harness(origin: .mutualAuthenticationRequired)
        h.store.read = .missing
        let peerKey = Data([4]) + Data(repeating: 0x12, count: 64)
        h.driver.start()
        h.driver.receiveHello(
            peer: "pad-host", authVersion: 1, recordVersion: 1,
            peerEnrollmentPublicKey: peerKey
        )

        XCTAssertEqual(h.transport.helloAcks.count, 1)
        XCTAssertTrue(h.transport.helloAcks[0].enrollment)
        XCTAssertEqual(
            h.transport.helloAcks[0].localEnrollmentPublicKey,
            h.crypto.enrollmentPublicKey
        )
        XCTAssertEqual(h.transport.enrollmentEnvelopes, [h.crypto.enrollmentEnvelope])

        h.driver.receivePeerAuth(
            proof: h.crypto.proof,
            peerChallenge: Data(repeating: 0x34, count: 32)
        )
        XCTAssertEqual(h.store.writes.count, 1)
        XCTAssertEqual(h.store.writes[0].0, "pad-host")
        XCTAssertEqual(h.store.writes[0].1, h.crypto.enrollmentSecret)
        XCTAssertEqual(h.transport.finalAuthAcks.map(\.proof), [h.crypto.mutualProof])
        XCTAssertEqual(h.driver.phase(), .ready)
    }

    func testStaleAndDuplicateAsyncCompletionsCannotAdvanceCurrentOperation() throws {
        try requireCore()
        let h = try Harness()
        h.capability.autoComplete = false
        h.startAndHello()
        XCTAssertEqual(h.driver.phase(), .capabilityCommit)
        let pending = try XCTUnwrap(h.capability.requests.first)
        let wrongOperation = MacPrivateResponderOperationContext(
            generation: pending.0.context.generation,
            operation: PortableSessionOperationID(
                rawValue: pending.0.context.operation.rawValue + 1
            )!
        )
        pending.1(.init(context: wrongOperation, result: .success(())))
        XCTAssertEqual(h.driver.phase(), .capabilityCommit)
        let wrongGeneration = MacPrivateResponderOperationContext(
            generation: PortableSessionGeneration(rawValue: 42)!,
            operation: pending.0.context.operation
        )
        pending.1(.init(context: wrongGeneration, result: .success(())))
        XCTAssertEqual(h.driver.phase(), .capabilityCommit)

        pending.1(.init(context: pending.0.context, result: .success(())))
        pending.1(.init(context: pending.0.context, result: .success(())))
        XCTAssertEqual(h.driver.phase(), .ready)
        XCTAssertEqual(h.observer.ready, 1)
    }

    func testCloseAndTimerFatalAreTerminalAndIdempotent() throws {
        try requireCore()
        let close = try Harness()
        close.startAndHello()
        close.driver.streamingStarted()
        close.driver.closeRequested()
        close.driver.closeRequested()
        XCTAssertEqual(close.driver.phase(), .closing)
        XCTAssertEqual(close.transport.closeCount, 1)
        XCTAssertEqual(close.admission.releases.count, 1)
        XCTAssertLessThan(
            try XCTUnwrap(close.log.entries.firstIndex(of: "release")),
            try XCTUnwrap(close.log.entries.firstIndex(of: "close"))
        )
        close.driver.transportClosed()
        close.driver.transportClosed()
        XCTAssertEqual(close.driver.phase(), .closed)
        XCTAssertEqual(close.observer.closed, 1)

        let timeout = try Harness()
        timeout.transport.autoOpen = false
        timeout.driver.start()
        let timerContext = try XCTUnwrap(timeout.timer.armed)
        timeout.timer.callback?(timerContext)
        timeout.timer.callback?(timerContext)
        XCTAssertEqual(timeout.driver.phase(), .fatal)
        XCTAssertEqual(timeout.observer.fatals, [.handshakeTimedOut])
        XCTAssertEqual(timeout.transport.closeCount, 1)
    }

    func testInitiatorConfigurationIsRejectedInsidePrivateTarget() throws {
        try requireCore()
        let h = try Harness()
        let invalid = PortableSessionConfiguration(
            generation: PortableSessionGeneration(rawValue: 42)!,
            firstOperationID: PortableSessionOperationID(rawValue: 1)!,
            localEnrollmentKey: PortableSessionArtifactID(rawValue: 1)!,
            side: .initiator,
            mediaRole: .receiver,
            origin: .trustedLocal,
            localIdentity: try PortableSessionIdentity("mac-sink")
        )
        XCTAssertThrowsError(try MacPrivateResponderSessionDriver(
            configuration: invalid,
            transport: h.transport,
            timer: h.timer,
            credentialStore: h.store,
            approval: h.approval,
            cryptography: h.crypto,
            admission: h.admission,
            capability: h.capability,
            observer: h.observer
        ))
    }

    private func requireCore() throws {
        guard PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust session ABI is disabled")
        }
    }
}
