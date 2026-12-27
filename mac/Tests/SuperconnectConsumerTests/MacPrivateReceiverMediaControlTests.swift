import Foundation
import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverMediaControlTests: XCTestCase {
    private static let localIdentity = try! PortableSessionIdentity("mac-media-control-tests")
    private final class CapturingTransport: InMemorySessionFixtureTransport {
        var onReceive: ((Data) -> Void)?
        var onStateChange: ((TransportState) -> Void)?
        var sent = [Data]()
        func start() {}
        func send(_ data: Data) { sent.append(data) }
        func stop() {}
    }

    func testExistingSenderControlsDecodeToExactOwnerTaggedValues() throws {
        let driver = MacPrivateReceiverMediaControlDriver(context: context())
        let transport = CapturingTransport()
        let sender = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        sender.start()

        sender.sendVideoConfig(
            width: 2_880,
            height: 1_920,
            codec: "h264",
            hdr: "off",
            lowLatency: true,
            refreshRate: 120
        )
        let config = try driver.receive(wireFrame(try XCTUnwrap(transport.sent.last))).get()
        XCTAssertEqual(config.context, context())
        XCTAssertEqual(config.event, .videoConfig(.init(
            width: 2_880,
            height: 1_920,
            codec: .h264,
            hdr: .off,
            lowLatency: true,
            refreshRate: 120
        )))

        sender.sendVideoEpoch(UInt32.max, firstFrameSeq: 0x0102_0304)
        let epoch = try driver.receive(wireFrame(try XCTUnwrap(transport.sent.last))).get()
        XCTAssertEqual(epoch.context, context())
        XCTAssertEqual(epoch.event, .videoEpoch(.init(
            epoch: UInt32.max,
            firstFrameSequence: 0x0102_0304
        )))

        let identity = PortableRecoveryIdentity(
            generation: 0xFEDC_BA98_7654_3210,
            recoveryID: 0xFFFF_FFFF_0000_0001,
            sourceFrameID: 0x89AB_CDEF
        )
        let payload = try XCTUnwrap(MediaRecoveryControl(type: .anchor, identity: identity).wirePayload)
        sender.sendPayload(channel: .control, payload: payload)
        let framedAnchor = try XCTUnwrap(transport.sent.last)
        let anchor = try driver.receive(wireFrame(framedAnchor)).get()
        XCTAssertEqual(anchor.context.owner.rawValue, 7)
        XCTAssertEqual(anchor.context.wireGeneration.rawValue, 70)
        XCTAssertEqual(anchor.context.sessionGeneration.rawValue, 41)
        XCTAssertEqual(anchor.event, .recoveryAnchor(identity))
    }

    func testRefreshRateOmissionUsesExistingSenderCanonicalZero() throws {
        let driver = MacPrivateReceiverMediaControlDriver(context: context())
        let transport = CapturingTransport()
        let sender = Session(transport: transport, role: "mac", localIdentity: Self.localIdentity)
        sender.start()
        sender.sendVideoConfig(
            width: 1_920,
            height: 1_080,
            codec: "h264",
            hdr: "off",
            lowLatency: false
        )
        let tagged = try driver.receive(wireFrame(try XCTUnwrap(transport.sent.last))).get()
        guard case .videoConfig(let config) = tagged.event else {
            return XCTFail("sender video_config did not classify as media")
        }
        XCTAssertEqual(config.refreshRate, 0)

        let legacy = try driver.receive(.control(
            flags: 0,
            payload: json(#"{"type":"video_config","codec":"h264","width":1920,"height":1080}"#)
        )).get()
        guard case .videoConfig(let legacyConfig) = legacy.event else {
            return XCTFail("legacy video_config did not classify as media")
        }
        XCTAssertFalse(legacyConfig.lowLatency)
        XCTAssertEqual(legacyConfig.refreshRate, 0)
    }

    func testMalformedClassesLatchTypedFailureOnlyForTheirOwner() throws {
        let oversized = Data(
            repeating: 0x20,
            count: MacPrivateReceiverMediaControlCodec.maxPayloadBytes + 1
        )
        let cases: [(String, Data, MacPrivateReceiverMediaControlFailureReason)] = [
            ("unknown-type", json(#"{"type":"future"}"#), .unknownMessageType),
            ("unknown-field", json(validConfig(extra: #", "future":1"#)), .invalidValue),
            ("duplicate", json(#"{"type":"video_epoch","videoEpoch":1,"videoEpoch":2,"firstFrameSeq":3}"#), .duplicateField),
            ("fraction", json(validConfig(width: "1920.0")), .invalidValue),
            ("exponent", json(validConfig(width: "192e1")), .invalidValue),
            ("boolean-number", json(validConfig(width: "true")), .invalidValue),
            ("dimension-low", json(validConfig(width: "15")), .invalidValue),
            ("dimension-high", json(validConfig(width: "8193")), .invalidValue),
            ("codec", json(validConfig(codec: "av1")), .invalidValue),
            ("hdr", json(validConfig(hdr: "pq")), .invalidValue),
            ("latency", json(validConfig(lowLatency: "1")), .invalidValue),
            ("refresh", json(validConfig(refreshRate: "241")), .invalidValue),
            ("epoch-overflow", json(#"{"type":"video_epoch","videoEpoch":4294967296,"firstFrameSeq":1}"#), .valueOutOfRange),
            ("anchor-zero", json(#"{"type":"recovery_anchor","schemaVersion":1,"streamGenerationHi":0,"streamGenerationLo":0,"recoveryIdHi":0,"recoveryIdLo":1,"sourceFrameId":1}"#), .invalidValue),
            ("oversized", oversized, .payloadTooLarge),
            ("invalid-utf8", Data([0x7b, 0xff, 0x7d]), .invalidUTF8),
        ]

        for (index, item) in cases.enumerated() {
            let driver = MacPrivateReceiverMediaControlDriver(context: context(
                owner: UInt64(index + 1),
                wire: UInt64(index + 101),
                session: UInt64(index + 201)
            ))
            let failed = failure(driver.receive(.control(flags: 0, payload: item.1)))
            XCTAssertEqual(failed.reason, item.2, item.0)
            XCTAssertEqual(failed.context.owner.rawValue, UInt64(index + 1), item.0)
            XCTAssertEqual(
                failure(driver.receive(.control(flags: 0, payload: json(validConfig())))),
                failed,
                "\(item.0) did not remain fail-closed"
            )
        }

        let healthy = MacPrivateReceiverMediaControlDriver(context: context(owner: 90))
        XCTAssertNoThrow(try healthy.receive(.control(
            flags: 0,
            payload: json(validConfig())
        )).get())
    }

    func testPostReadyClassifierKeepsVideoConfigOutOfSessionSink() throws {
        let media = MacPrivateReceiverMediaControlDriver(context: context())
        let classifier = MacPrivateReceiverPostReadyControlClassifier(media: media)
        var readySessionControlCalls = 0
        var readySessionFailed = false
        let frame = MacReceiverWireFrame.control(flags: 0, payload: json(validConfig()))

        switch classifier.classify(frame) {
        case .media(let result):
            let tagged = try result.get()
            guard case .videoConfig = tagged.event else {
                return XCTFail("recognized post-ready control carried wrong event")
            }
        case .other:
            readySessionControlCalls += 1
        }
        XCTAssertEqual(readySessionControlCalls, 0)
        XCTAssertFalse(readySessionFailed)

        let malformed = MacReceiverWireFrame.control(
            flags: 0,
            payload: json(validConfig(extra: #", "future":1"#))
        )
        switch classifier.classify(malformed) {
        case .media(let result):
            XCTAssertThrowsError(try result.get())
        case .other:
            readySessionFailed = true
        }
        XCTAssertFalse(readySessionFailed, "malformed media control leaked into ready Session")

        let sessionFrame = MacReceiverWireFrame.control(
            flags: 0,
            payload: json(#"{"type":"hello","peerId":"pad"}"#)
        )
        if case .other(let tagged) = classifier.classify(sessionFrame) {
            XCTAssertEqual(tagged.context, context())
            readySessionControlCalls += 1
        }
        XCTAssertEqual(readySessionControlCalls, 1)
    }

    private func context(
        owner: UInt64 = 7,
        wire: UInt64 = 70,
        session: UInt64 = 41
    ) -> MacPrivateSessionControlWireContext {
        .init(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
            sessionGeneration: PortableSessionGeneration(rawValue: session)!
        )
    }

    private func wireFrame(_ record: Data) throws -> MacReceiverWireFrame {
        let frame = try XCTUnwrap(try FrameDecoder().push(record).first)
        return .control(flags: frame.flags, payload: frame.payload)
    }

    private func validConfig(
        width: String = "1920",
        codec: String = "h264",
        hdr: String = "off",
        lowLatency: String = "false",
        refreshRate: String = "60",
        extra: String = ""
    ) -> String {
        #"{"type":"video_config","width":\#(width),"height":1080,"codec":"\#(codec)","hdr":"\#(hdr)","lowLatency":\#(lowLatency),"refreshRate":\#(refreshRate)\#(extra)}"#
    }

    private func json(_ text: String) -> Data { Data(text.utf8) }

    private func failure<Value>(
        _ result: Result<Value, MacPrivateReceiverMediaControlFailure>
    ) -> MacPrivateReceiverMediaControlFailure {
        guard case .failure(let failure) = result else {
            XCTFail("expected typed fail-closed result")
            fatalError("test continuation after missing failure")
        }
        return failure
    }
}
