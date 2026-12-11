import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateUdp

final class SessionUdpNegotiationTests: XCTestCase {
    private static let localIdentity = try! PortableSessionIdentity("mac-udp-tests")
    private final class MockTransport: Transport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        private(set) var sent: [Data] = []

        func start() { onStateChange?(.ready) }
        func send(_ data: Data) { sent.append(data) }
        func stop() {}

        func feed(_ object: [String: Any]) {
            let payload = try! JSONSerialization.data(withJSONObject: object)
            onReceive?(FrameCodec.encode(channel: .control, payload: payload))
        }

        func feedControl(_ payload: Data) {
            onReceive?(FrameCodec.encode(channel: .control, payload: payload))
        }
    }

    private func controlObject(_ data: Data) throws -> [String: Any] {
        let frames = try FrameDecoder().push(data)
        return try XCTUnwrap(JSONSerialization.jsonObject(with: try XCTUnwrap(frames.first?.payload))
            as? [String: Any])
    }

    private func startTrustedLocal(_ session: Session) {
        session.peerIsLoopback = true
        session.start()
    }

    func testHelloAdvertisesUdpV2AndMatchingAckIsRecorded() throws {
        let baselineTransport = MockTransport()
        let baseline = Session(transport: baselineTransport, role: "mac", localIdentity: Self.localIdentity)
        baseline.peerIsLoopback = true
        baseline.start()
        let baselineHello = try controlObject(try XCTUnwrap(baselineTransport.sent.first))
        XCTAssertNil(baselineHello["udpVideoVersion"],
                     "the Standard session must not advertise UDP without an injected driver")

        let transport = MockTransport()
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            udpVideoVersion: UdpVideoPacket.version
        )
        session.peerIsLoopback = true
        session.start()

        let hello = try controlObject(try XCTUnwrap(transport.sent.first))
        XCTAssertEqual(hello["udpVideoVersion"] as? Int, Int(UdpVideoPacket.version))
        XCTAssertEqual(hello["frameMetaVersion"] as? Int, Int(VideoFrameMeta.latestVersion))

        transport.feed(["type": "hello_ack", "peerId": "pad", "authVersion": 1,
                        "udpVideoPort": 8890, "udpVideoVersion": Int(UdpVideoPacket.version),
                        "frameMetaVersion": Int(VideoFrameMeta.latestVersion)])
        XCTAssertEqual(session.peerUdpVideoPort, 8890)
        XCTAssertEqual(session.peerUdpVideoVersion, Int(UdpVideoPacket.version))
        XCTAssertEqual(session.peerFrameMetaVersion, Int(VideoFrameMeta.latestVersion))
        XCTAssertEqual(session.peerAcceptedMediaRole, .sink)
    }

    func testHelloRolesAreCanonicalSourceInitiatorFacts() throws {
        let transport = MockTransport()
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            supportedMediaRoles: [.source],
            desiredMediaRole: .source
        )
        session.start()

        let hello = try controlObject(try XCTUnwrap(transport.sent.first))
        XCTAssertEqual(hello["supportedRoles"] as? [String], ["host"])
        XCTAssertEqual(hello["desiredRole"] as? String, "host")
    }

    func testHelloAdvertisesProjectionMode() throws {
        let transport = MockTransport()
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: Self.localIdentity,
            projectionMode: .mirror
        )
        session.start()

        let hello = try controlObject(try XCTUnwrap(transport.sent.first))
        XCTAssertEqual(hello["projectionMode"] as? String, "mirror")
    }

    func testMismatchedAcceptedRoleFailsBeforeConnect() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        session.peerIsLoopback = true
        var errors = [String]()
        var connected = false
        session.onError = { errors.append($0) }
        session.onConnected = { connected = true }
        session.start()

        transport.feed(["type": "hello_ack", "peerId": "bad-peer", "acceptedRole": "host"])

        XCTAssertFalse(connected)
        XCTAssertEqual(errors, ["transport failed: portable CONTROL classifier rejected payload"])
        XCTAssertNil(session.peerAcceptedMediaRole)
    }

    func testUdpPortWithoutVersionFailsClosedToTcp() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        session.peerIsLoopback = true
        var errors = [String]()
        session.onError = { errors.append($0) }
        session.start()
        transport.feed(["type": "hello_ack", "peerId": "old-pad", "authVersion": 1,
                        "udpVideoPort": 8890])

        XCTAssertEqual(session.peerUdpVideoPort, 0)
        XCTAssertEqual(session.peerUdpVideoVersion, 0)
        XCTAssertEqual(session.peerFrameMetaVersion, 1)
        XCTAssertEqual(errors, ["transport failed: portable CONTROL classifier rejected payload"])
    }

    func testVideoEpochControlPreservesUInt32() throws {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        startTrustedLocal(session)
        session.sendVideoEpoch(UInt32.max, firstFrameSeq: 0x0102_0304)

        let control = try controlObject(try XCTUnwrap(transport.sent.last))
        XCTAssertEqual(control["type"] as? String, "video_epoch")
        XCTAssertEqual((control["videoEpoch"] as? NSNumber)?.uint64Value, UInt64(UInt32.max))
        XCTAssertEqual((control["firstFrameSeq"] as? NSNumber)?.uint64Value, 0x0102_0304)
    }

    func testInputResetIsReliableControlAndSurfacesReason() throws {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var receivedReason: String?
        session.onInputReset = { receivedReason = $0 }
        startTrustedLocal(session)

        session.sendInputReset(reason: "right_alt")
        let outbound = try controlObject(try XCTUnwrap(transport.sent.last))
        XCTAssertEqual(outbound["type"] as? String, "input_reset")
        XCTAssertEqual(outbound["reason"] as? String, "right_alt")

        transport.feed(["type": "input_reset", "reason": "focus_lost"])
        XCTAssertEqual(receivedReason, "focus_lost")
        XCTAssertNil(InputResetControl(reason: "bad-reason"))
    }

    func testHeartbeatAndByeUseCanonicalRustControlWire() throws {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var rtt: Double?
        session.onRTT = { rtt = $0 }
        startTrustedLocal(session)

        session.sendPing()
        let ping = try controlObject(try XCTUnwrap(transport.sent.last))
        XCTAssertEqual(ping["type"] as? String, "ping")
        XCTAssertEqual(ping["seq"] as? Int, 1)
        XCTAssertNotNil(ping["t0"])
        transport.feedControl(try XCTUnwrap(
            SessionControlWire.pong(sequence: 1, t0: 1, t1: 2, t2: nil).wirePayload))
        XCTAssertNotNil(rtt)

        session.sendBye()
        XCTAssertEqual(try controlObject(try XCTUnwrap(transport.sent.last))["type"] as? String,
                       "bye")
        XCTAssertNil(SessionControlWire.ping(sequence: 0, t0: nil).wirePayload)
    }

    func testReceiverProgressSurfacesAllReceiverStages() throws {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var received: ReceiverProgress?
        session.onReceiverProgress = { received = $0 }
        startTrustedLocal(session)

        transport.feed([
            "type": "receiver_progress",
            "schemaVersion": 1,
            "sessionGeneration": 7,
            "decoderGeneration": 11,
            "receiverComplete": 101,
            "decoderSubmitted": 99,
            "decoderOutput": 97,
            "renderCalled": 96,
            "lastReceiverCompleteFrameId": 1001,
            "lastDecoderSubmittedFrameId": 999,
            "lastDecoderOutputFrameId": 997,
            "lastRenderCalledFrameId": 996,
            "awaitingKeyframe": false,
        ])

        XCTAssertEqual(received, ReceiverProgress(
            sessionGeneration: 7,
            decoderGeneration: 11,
            receiverComplete: 101,
            decoderSubmitted: 99,
            decoderOutput: 97,
            renderCalled: 96,
            lastReceiverCompleteFrameId: 1001,
            lastDecoderSubmittedFrameId: 999,
            lastDecoderOutputFrameId: 997,
            lastRenderCalledFrameId: 996,
            awaitingKeyframe: false
        ))
    }

    func testAnchorAcceptedSurfacesExactEpochHalvesAndFrameId() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var received: (UInt32, UInt32, UInt32)?
        session.onAnchorAccepted = { hi, lo, frameId in received = (hi, lo, frameId) }
        startTrustedLocal(session)

        transport.feed([
            "type": "anchor_accepted",
            "streamEpochHi": UInt32.max,
            "streamEpochLo": 0x0102_0304,
            "sourceFrameId": UInt32.max,
        ])

        XCTAssertEqual(received?.0, UInt32.max)
        XCTAssertEqual(received?.1, 0x0102_0304)
        XCTAssertEqual(received?.2, UInt32.max)
    }

    func testRecoveryAcknowledgementsSurfaceOnlyExactFullTransactionIdentity() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var accepted: [PortableRecoveryIdentity] = []
        var output: [PortableRecoveryIdentity] = []
        session.onRecoveryAnchorAccepted = { accepted.append($0.identity) }
        session.onRecoveryAnchorOutput = { output.append($0.identity) }
        startTrustedLocal(session)
        let identity = PortableRecoveryIdentity(
            generation: 0xFEDC_BA98_7654_3210,
            recoveryID: 0xFFFF_FFFF_0000_0001,
            sourceFrameID: 0x89AB_CDEF)

        transport.feed(MediaRecoveryControl(type: .accepted, identity: identity).object)
        transport.feed(MediaRecoveryControl(type: .output, identity: identity).object)
        XCTAssertEqual(accepted, [identity])
        XCTAssertEqual(output, [identity])

        var malformed = MediaRecoveryControl(type: .output, identity: identity).object
        malformed["streamGenerationHi"] = true
        transport.feed(malformed)
        malformed = MediaRecoveryControl(type: .accepted, identity: identity).object
        malformed["recoveryIdLo"] = 1.5
        transport.feed(malformed)
        XCTAssertEqual(accepted, [identity])
        XCTAssertEqual(output, [identity])
    }

    func testMalformedReceiverProgressFailsClosedWithoutReplacingLastGoodReport() {
        let transport = MockTransport()
        let session = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        var reports: [ReceiverProgress] = []
        session.onReceiverProgress = { reports.append($0) }
        startTrustedLocal(session)

        let valid: [String: Any] = [
            "type": "receiver_progress", "schemaVersion": 1, "sessionGeneration": 1,
            "decoderGeneration": 1,
            "receiverComplete": 1, "decoderSubmitted": 1, "decoderOutput": 1, "renderCalled": 1,
            "lastReceiverCompleteFrameId": 1, "lastDecoderSubmittedFrameId": 1,
            "lastDecoderOutputFrameId": 1, "lastRenderCalledFrameId": 1,
            "awaitingKeyframe": false,
        ]
        transport.feed(valid)
        transport.feed(valid.merging(["schemaVersion": 2]) { _, new in new })
        transport.feed(valid.merging(["sessionGeneration": 0]) { _, new in new })
        transport.feed(valid.merging(["decoderOutput": -1]) { _, new in new })
        transport.feed(valid.merging(["awaitingKeyframe": "false"]) { _, new in new })

        XCTAssertEqual(reports.count, 1)
    }
}
