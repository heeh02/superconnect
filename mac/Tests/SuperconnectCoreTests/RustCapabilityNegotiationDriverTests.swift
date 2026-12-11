#if SC_RUST_SESSION_TESTS
import Foundation
import XCTest
@testable import SuperconnectCore

final class RustCapabilityNegotiationDriverTests: XCTestCase {
    private static let localIdentity = try! PortableSessionIdentity("mac-capability-tests")
    private final class MockTransport: Transport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        private(set) var sent = [Data]()

        func start() { onStateChange?(.ready) }
        func send(_ data: Data) { sent.append(data) }
        func stop() {}

        func feed(_ object: [String: Any]) {
            let payload = try! JSONSerialization.data(withJSONObject: object)
            onReceive?(FrameCodec.encode(channel: .control, payload: payload))
        }

        var controls: [[String: Any]] {
            sent.compactMap { frame in
                guard let decoded = try? FrameDecoder().push(frame),
                      let payload = decoded.first?.payload else { return nil }
                return try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
            }
        }
    }

    private static let mirrorAuthorization: SessionCapabilityAuthorization = [
        .mediaHost, .projectionMirror, .transportTCP,
    ]

    func testIntentProfileUsesRawCanonicalDataSeam() throws {
        let intent = PortableCapabilityIntentResolved(.legacyV1)
        let driver = try RustCapabilityNegotiationDriver(
            generation: 1, localRole: .source, projection: .extend,
            authorized: [.mediaHost, .projectionExtend, .transportTCP],
            intentProductProfile: .init(exact: intent), collaborationIntent: .legacyV1)
        var raw = [Data]()
        driver.sendWireControl = { raw.append($0) }
        driver.begin(peerVersion: nil, peerIntentVersion: 2)
        XCTAssertEqual(try PortableCapabilityIntentProfileWireCodec.decode(XCTUnwrap(raw.first)).generation, 1)
    }

    func testNegotiatedMirrorUsesTypedEnvelopeAndConnectsOnce() throws {
        let transport = MockTransport()
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            projectionMode: .mirror,
            authorizedCapabilities: Self.mirrorAuthorization
        )
        session.peerIsLoopback = true
        var connected = 0
        session.onConnected = { connected += 1 }
        session.start()

        XCTAssertEqual(transport.controls.first?["capabilityNegotiationVersion"] as? Int, 1)
        transport.feed([
            "type": "hello_ack", "peerId": "pad", "acceptedRole": "receiver",
            "capabilityNegotiationVersion": 1,
        ])
        XCTAssertEqual(connected, 0)
        let offer = try XCTUnwrap(transport.controls.last?["capabilityEnvelope"] as? [String: Any])
        XCTAssertEqual(offer["kind"] as? String, "offer")
        XCTAssertEqual(offer["projection"] as? String, "mirror")
        XCTAssertEqual(offer["offererRole"] as? String, "host")
        XCTAssertEqual(offer["selectorRole"] as? String, "receiver")
        XCTAssertEqual(offer["transport"] as? String, "tcp")

        let selection: [String: Any] = [
            "type": "capability", "capabilityEnvelope": [
                "kind": "selection", "generation": try XCTUnwrap(offer["generation"]),
                "version": 1, "capabilities": "0", "offererRole": "host",
                "selectorRole": "receiver", "projection": "mirror", "transport": "tcp",
            ],
        ]
        transport.feed(selection)
        transport.feed(selection)
        XCTAssertEqual(connected, 1)
        let commit = try XCTUnwrap(transport.controls.last?["capabilityEnvelope"] as? [String: Any])
        XCTAssertEqual(commit["kind"] as? String, "commit")
        XCTAssertEqual(commit["projection"] as? String, "mirror")
    }

    func testLegacyExtendRemainsCompatible() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        session.peerIsLoopback = true
        var connected = 0
        session.onConnected = { connected += 1 }
        session.start()
        transport.feed(["type": "hello_ack", "peerId": "legacy"])
        XCTAssertEqual(connected, 1)
        XCTAssertFalse(transport.controls.contains { $0["type"] as? String == "capability" })
    }

    func testLegacyPeerCannotSilentlyDowngradeMirrorToExtend() {
        let transport = MockTransport()
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            projectionMode: .mirror,
            authorizedCapabilities: Self.mirrorAuthorization
        )
        session.peerIsLoopback = true
        var connected = 0
        var errors = [String]()
        session.onConnected = { connected += 1 }
        session.onError = { errors.append($0) }
        session.start()
        transport.feed(["type": "hello_ack", "peerId": "legacy"])
        XCTAssertEqual(connected, 0)
        XCTAssertTrue(errors.contains { $0.contains("capability") })
        XCTAssertNil(session.peerId)
        XCTAssertNil(session.peerAcceptedMediaRole)
    }

    func testNegotiatedSelectionMustMatchAuthorizedProjection() throws {
        let transport = MockTransport()
        let session = Session(
            transport: transport, role: "mac", localIdentity: Self.localIdentity,
            projectionMode: .mirror,
            authorizedCapabilities: Self.mirrorAuthorization)
        session.peerIsLoopback = true
        var connected = 0
        var errors = [String]()
        session.onConnected = { connected += 1 }
        session.onError = { errors.append($0) }
        session.start()
        transport.feed([
            "type": "hello_ack", "peerId": "pad", "acceptedRole": "receiver",
            "capabilityNegotiationVersion": 1,
        ])
        let offer = try XCTUnwrap(transport.controls.last?["capabilityEnvelope"] as? [String: Any])
        transport.feed([
            "type": "capability", "capabilityEnvelope": [
                "kind": "selection", "generation": try XCTUnwrap(offer["generation"]),
                "version": 1, "capabilities": "0", "offererRole": "host",
                "selectorRole": "receiver", "projection": "extend", "transport": "tcp",
            ],
        ])
        XCTAssertEqual(connected, 0)
        XCTAssertTrue(
            errors.contains { $0.contains("capability") },
            "unexpected errors: \(errors)"
        )
    }

    func testMalformedEnvelopeFailsClosed() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        session.peerIsLoopback = true
        var connected = 0
        var errors = [String]()
        session.onConnected = { connected += 1 }
        session.onError = { errors.append($0) }
        session.start()
        transport.feed([
            "type": "hello_ack", "peerId": "pad", "acceptedRole": "receiver",
            "capabilityNegotiationVersion": 1,
        ])
        transport.feed([
            "type": "capability", "capabilityEnvelope": [
                "kind": "selection", "generation": 1, "version": 1,
                "capabilities": "0", "offererRole": "host", "selectorRole": "receiver",
                "projection": "extend", "transport": "tcp",
            ],
        ])
        XCTAssertEqual(connected, 0)
        XCTAssertEqual(errors, ["transport failed: portable CONTROL classifier rejected payload"])
    }
}
#endif
