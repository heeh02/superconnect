import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderSessionCoordinatorTests: XCTestCase {
    func testTrustedHelloFlowsFromOwnerTaggedWireIntoOnlySessionReducer() throws {
        try requireCore()
        let harness = try Harness(owner: 7, generation: 41)
        harness.coordinator.start()

        let result = harness.coordinator.receive(.control(flags: 0, payload: helloPayload()))
        guard case .success(.peerHello(let hello)) = result else {
            return XCTFail("unexpected result: \(result)")
        }
        XCTAssertEqual(hello.identity.rawValue, "pad-host")
        XCTAssertEqual(harness.session.phase(), .ready)
        XCTAssertEqual(harness.observer.ready, 1)
        XCTAssertEqual(harness.admission.claims.count, 1)
        XCTAssertEqual(harness.transport.finalHelloAcks.count, 1)
    }

    func testKnownSecretAuthFlowsThroughSameOwnerAndBecomesReady() throws {
        try requireCore()
        let harness = try Harness(
            owner: 7,
            generation: 41,
            origin: .mutualAuthenticationRequired
        )
        harness.store.read = .present(Data(repeating: 0x22, count: 32))
        harness.coordinator.start()
        XCTAssertNoThrow(try harness.coordinator.receive(.control(
            flags: 0,
            payload: helloPayload(authVersion: 1)
        )).get())
        XCTAssertEqual(harness.session.phase(), .mutualAuth)

        let authText = "{\"type\":\"auth\",\"proof\":\"" +
            harness.crypto.proof.base64EncodedString() +
            "\",\"macNonce\":\"" +
            Data(repeating: 0x33, count: 32).base64EncodedString() + "\"}"
        let auth = Data(authText.utf8)
        XCTAssertNoThrow(try harness.coordinator.receive(.control(flags: 0, payload: auth)).get())
        XCTAssertEqual(harness.session.phase(), .ready)
        XCTAssertEqual(harness.observer.ready, 1)
    }

    func testMalformedControlTerminatesOnlyItsOwnerCoordinator() throws {
        try requireCore()
        let first = try Harness(owner: 7, generation: 41)
        let second = try Harness(owner: 8, generation: 42)
        first.coordinator.start()
        second.coordinator.start()

        let malformed = first.coordinator.receive(.control(
            flags: 0,
            payload: Data("{\"type\":\"hello\",\"peerId\":\"a\",\"peerId\":\"b\"}".utf8)
        ))
        guard case .failure(let failure) = malformed else {
            return XCTFail("malformed control unexpectedly accepted")
        }
        XCTAssertEqual(failure.context, first.context)
        XCTAssertEqual(failure.reason, .wire(.duplicateField))
        XCTAssertEqual(first.session.phase(), .fatal)
        XCTAssertEqual(first.transport.closeCount, 1)

        XCTAssertNoThrow(try second.coordinator.receive(.control(
            flags: 0,
            payload: helloPayload()
        )).get())
        XCTAssertEqual(second.session.phase(), .ready)
        XCTAssertEqual(second.observer.ready, 1)
    }

    func testHelloCannotBeSilentlyDroppedWhileTransportOpenIsPending() throws {
        try requireCore()
        let harness = try Harness(owner: 7, generation: 41)
        harness.transport.autoOpen = false
        harness.coordinator.start()
        XCTAssertEqual(harness.session.phase(), .transport)

        let result = harness.coordinator.receive(.control(flags: 0, payload: helloPayload()))
        guard case .failure(let failure) = result else {
            return XCTFail("hello was silently accepted before transport open")
        }
        XCTAssertEqual(failure.reason, .sessionNotReady)
        XCTAssertEqual(harness.session.phase(), .fatal)
        XCTAssertEqual(harness.transport.closeCount, 1)
    }

    func testReleaseIsIdempotentAndRejectsAllLateFrames() throws {
        try requireCore()
        let harness = try Harness(owner: 7, generation: 41)
        harness.coordinator.start()
        XCTAssertNoThrow(try harness.coordinator.receive(.control(
            flags: 0,
            payload: helloPayload()
        )).get())

        harness.coordinator.release()
        harness.coordinator.release()
        XCTAssertEqual(harness.session.phase(), .closed)
        let late = harness.coordinator.receive(.control(flags: 0, payload: helloPayload()))
        guard case .failure(let failure) = late else { return XCTFail("late frame accepted") }
        XCTAssertEqual(failure.context, harness.context)
        XCTAssertEqual(failure.reason, .released)
        XCTAssertEqual(harness.observer.closed, 1)
    }

    func testConstructionRejectsMismatchedSessionGeneration() throws {
        try requireCore()
        let harness = try Harness(owner: 7, generation: 41)
        let mismatched = MacPrivateSessionControlWireContext(
            owner: harness.context.owner,
            wireGeneration: harness.context.wireGeneration,
            sessionGeneration: PortableSessionGeneration(rawValue: 42)!
        )
        XCTAssertThrowsError(try MacPrivateResponderSessionCoordinator(
            context: mismatched,
            session: harness.session,
            capability: harness.capability,
            capabilityOutbound: harness.transport
        )) { error in
            XCTAssertEqual(error as? MacPrivateResponderSessionCoordinatorError, .generationMismatch)
        }
    }

    private func requireCore() throws {
        guard PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust session ABI is disabled")
        }
    }

    private func helloPayload(authVersion: Int? = nil) -> Data {
        var fields = [
            "\"type\":\"hello\"",
            "\"role\":\"mac\"",
            "\"protocolVersion\":2",
            "\"frameMetaVersion\":2",
            "\"app\":\"superconnect\"",
            "\"peerId\":\"pad-host\"",
            "\"platform\":\"macos\"",
            "\"supportedRoles\":[\"host\"]",
            "\"desiredRole\":\"host\"",
            "\"projectionMode\":\"extend\"",
            "\"capabilityNegotiationVersion\":1",
        ]
        if let authVersion {
            let enrollmentKey = (Data([4]) + Data(repeating: 0x44, count: 64))
                .base64EncodedString()
            fields.append("\"authVersion\":\(authVersion)")
            fields.append("\"recordVersion\":1")
            fields.append("\"ephPub\":\"\(enrollmentKey)\"")
        }
        return Data(("{" + fields.joined(separator: ",") + "}").utf8)
    }
}

private struct Harness {
    let context: MacPrivateSessionControlWireContext
    let transport: FakeResponderTransport
    let store = FakeResponderCredentialStore()
    let crypto = FakeResponderCrypto()
    let admission: FakeResponderAdmission
    let observer = FakeResponderObserver()
    let capability = FakeResponderCapability()
    let session: MacPrivateResponderSessionDriver
    let coordinator: MacPrivateResponderSessionCoordinator

    init(
        owner: UInt64,
        generation: UInt64,
        origin: PortableSessionOrigin = .trustedLocal
    ) throws {
        let log = ResponderDriverTestLog()
        transport = FakeResponderTransport(log: log)
        admission = FakeResponderAdmission(log: log)
        let typedGeneration = PortableSessionGeneration(rawValue: generation)!
        context = MacPrivateSessionControlWireContext(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: owner)!,
            sessionGeneration: typedGeneration
        )
        session = try MacPrivateResponderSessionDriver(
            configuration: PortableSessionConfiguration(
                generation: typedGeneration,
                firstOperationID: PortableSessionOperationID(rawValue: 100)!,
                localEnrollmentKey: PortableSessionArtifactID(rawValue: 60)!,
                side: .responder,
                mediaRole: .receiver,
                origin: origin,
                localIdentity: try PortableSessionIdentity("mac-sink")
            ),
            transport: transport,
            timer: FakeResponderTimer(),
            credentialStore: store,
            approval: FakeResponderApproval(),
            cryptography: crypto,
            admission: admission,
            capability: capability,
            observer: observer
        )
        coordinator = try MacPrivateResponderSessionCoordinator(
            context: context,
            session: session,
            capability: capability,
            capabilityOutbound: transport
        )
    }
}
