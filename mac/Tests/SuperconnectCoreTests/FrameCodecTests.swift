import XCTest
@testable import SuperconnectCore
import SuperconnectCoreFFI

/// Cross-language conformance: every frame in proto/vectors.json must
/// encode to exactly `frameHex`, and `frameHex` must decode back to the
/// same (channel, flags, payload). The C++ host test asserts the same file.
final class FrameCodecTests: XCTestCase {

    struct VectorFile: Decodable { let vectors: [Vector] }
    struct Vector: Decodable {
        let name: String
        let channel: UInt8
        let flags: UInt8
        let payloadHex: String
        let frameHex: String
    }

    /// Locate proto/vectors.json relative to this source file:
    /// .../superconnect/mac/Tests/SuperconnectCoreTests/FrameCodecTests.swift
    /// → up 4 → .../superconnect → proto/vectors.json
    private func loadVectors() throws -> [Vector] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // SuperconnectCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // mac
            .deletingLastPathComponent()  // superconnect (repo root)
            .appendingPathComponent("proto/vectors.json")
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(VectorFile.self, from: data).vectors
    }

    func testEncodeMatchesGolden() throws {
        for v in try loadVectors() {
            let payload = Data(hexString: v.payloadHex)
            let frame = FrameCodec.encode(channel: v.channel, flags: v.flags, payload: payload)
            XCTAssertEqual(frame.hexEncodedString, v.frameHex, "encode mismatch for \(v.name)")
        }
    }

    func testDecodeMatchesGolden() throws {
        for v in try loadVectors() {
            let decoder = FrameDecoder()
            let frames = try decoder.push(Data(hexString: v.frameHex))
            XCTAssertEqual(frames.count, 1, "expected exactly one frame for \(v.name)")
            let f = frames[0]
            XCTAssertEqual(f.channel, v.channel, "channel mismatch for \(v.name)")
            XCTAssertEqual(f.flags, v.flags, "flags mismatch for \(v.name)")
            XCTAssertEqual(f.payload.hexEncodedString, v.payloadHex, "payload mismatch for \(v.name)")
        }
    }

    /// The decoder must reassemble a frame delivered one byte at a time.
    func testDecodeHandlesFragmentation() throws {
        let decoder = FrameDecoder()
        let full = Data(hexString: "010104000000deadbeef")
        var collected = [Frame]()
        for byte in full {
            collected += try decoder.push(Data([byte]))
        }
        XCTAssertEqual(collected.count, 1)
        XCTAssertEqual(collected[0].channel, 1)
        XCTAssertEqual(collected[0].flags, 1)
        XCTAssertEqual(collected[0].payload.hexEncodedString, "deadbeef")
    }

    /// Two frames concatenated in one read must both come out.
    func testDecodeHandlesCoalescing() throws {
        let decoder = FrameDecoder()
        let two = Data(hexString: "0000020000006869" + "020000000000")
        let frames = try decoder.push(two)
        XCTAssertEqual(frames.count, 2)
        XCTAssertEqual(frames[0].channel, 0)
        XCTAssertEqual(frames[1].channel, 2)
        XCTAssertTrue(frames[1].payload.isEmpty)
    }

    func testDecoderHandlesLargeCoalescedFramesAndRejectsExactOversize() throws {
        let payload = Data(repeating: 0x5a, count: FrameCodec.maxPayload / 2 + 1)
        let frame = FrameCodec.encode(channel: 1, flags: 2, payload: payload)
        let decoded = try FrameDecoder().push(frame + frame)
        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].payload, payload)
        XCTAssertEqual(decoded[1].payload, payload)

        let declaredLength = FrameCodec.maxPayload + 7
        var encodedLength = UInt32(declaredLength).littleEndian
        let oversizedHeader = Data([1, 0]) + withUnsafeBytes(of: &encodedLength) { Data($0) }
        XCTAssertThrowsError(try FrameDecoder().push(oversizedHeader)) { error in
            XCTAssertEqual(error as? FrameError, .payloadTooLarge(declaredLength))
        }
    }

    func testAuthenticatedRecordsSeparateTypesAndRejectReplayOrTampering() throws {
        let secret = Data(repeating: 0x11, count: 32)
        let responderChallenge = Data(repeating: 0x33, count: 32)
        let initiatorChallenge = Data(repeating: 0x44, count: 32)
        let initiator = try PortableRecordRuntime(
            pairSecret: secret, initiatorPeerID: "mac-peer", responderPeerID: "pad-peer",
            responderChallenge: responderChallenge, initiatorChallenge: initiatorChallenge,
            sealDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER),
            openDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR))
        let responder = try PortableRecordRuntime(
            pairSecret: secret, initiatorPeerID: "mac-peer", responderPeerID: "pad-peer",
            responderChallenge: responderChallenge, initiatorChallenge: initiatorChallenge,
            sealDirection: UInt8(SC_RECORD_DIRECTION_RESPONDER_TO_INITIATOR),
            openDirection: UInt8(SC_RECORD_DIRECTION_INITIATOR_TO_RESPONDER))

        let control = try initiator.seal(
            channel: Channel.control.rawValue, flags: 0xa5, plaintext: Data("control".utf8))
        let video = try initiator.seal(
            channel: Channel.video.rawValue, flags: 1, plaintext: Data("video".utf8))
        XCTAssertEqual(control[16..<24], Data([1, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(video[16..<24], Data([1, 0, 0, 0, 0, 0, 0, 0]))
        XCTAssertEqual(try responder.open(channel: Channel.video.rawValue, record: video),
                       PortableOpenedRecord(flags: 1, payload: Data("video".utf8)))
        XCTAssertEqual(try responder.open(channel: Channel.control.rawValue, record: control),
                       PortableOpenedRecord(flags: 0xa5, payload: Data("control".utf8)))
        XCTAssertThrowsError(try responder.open(channel: Channel.control.rawValue, record: control))

        let input = try initiator.seal(
            channel: Channel.input.rawValue, flags: 0, plaintext: Data())
        var tampered = input
        tampered[tampered.count - 1] ^= 1
        XCTAssertThrowsError(try responder.open(channel: Channel.input.rawValue, record: tampered))
        XCTAssertEqual(
            try responder.open(channel: Channel.input.rawValue, record: input).payload, Data())
    }
}
