import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateUdp

/// FrameIdentityV1 wire-format tests: the 16-byte VideoFrameMeta prefix (TCP payload head / UDP
/// fragment 0) and the UDP viability probe packet. Both are pure byte formats — asserted exactly.
final class VideoFrameMetaTests: XCTestCase {

    func testWireFormatBytes() {
        let meta = VideoFrameMeta.encode(VideoFrameMeta.Fields(
            isSynthetic: true, isKeyframe: true,
            sourceFrameID: 0x0102_0304, captureTimeMs: 0x0A0B_0C0D, accessUnitSeq: 0x1112_1314))
        XCTAssertEqual(meta.count, VideoFrameMeta.size)
        XCTAssertEqual([UInt8](meta),
                       [0x53, 0x4D, 0x01, 0x03,          // 'S' 'M' v1 flags(synthetic|keyframe)
                        0x04, 0x03, 0x02, 0x01,          // sourceFrameID LE
                        0x0D, 0x0C, 0x0B, 0x0A,          // captureTimeMs LE
                        0x14, 0x13, 0x12, 0x11])         // accessUnitSeq LE
    }

    func testRoundTrip() {
        let fields = VideoFrameMeta.Fields(isSynthetic: false, isKeyframe: true,
                                           sourceFrameID: 4242, captureTimeMs: 999_000,
                                           accessUnitSeq: 77)
        let payload = VideoFrameMeta.encode(fields) + Data([0, 0, 0, 1, 0x67])
        let parsed = VideoFrameMeta.parse(payload)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.fields, fields)
        XCTAssertEqual(parsed?.rest, Data([0, 0, 0, 1, 0x67]))
    }

    func testV2WireFormatAndRoundTripCarriesStreamEpoch() {
        let fields = VideoFrameMeta.Fields(
            isSynthetic: false, isKeyframe: true,
            sourceFrameID: 0x0102_0304, captureTimeMs: 0x1112_1314,
            accessUnitSeq: 0x2122_2324, streamEpoch: 0xA1A2_A3A4_A5A6_A7A8)
        let encoded = VideoFrameMeta.encode(fields, wireVersion: VideoFrameMeta.latestVersion)
        XCTAssertEqual(encoded.count, VideoFrameMeta.v2Size)
        XCTAssertEqual([UInt8](encoded.prefix(12)),
                       [0x53, 0x4D, 0x02, 0x02,
                        0xA8, 0xA7, 0xA6, 0xA5, 0xA4, 0xA3, 0xA2, 0xA1])
        let payload = encoded + Data([0, 0, 0, 1, 0x26])
        XCTAssertEqual(VideoFrameMeta.parse(payload)?.fields, fields)
        XCTAssertEqual(VideoFrameMeta.parse(payload)?.rest, Data([0, 0, 0, 1, 0x26]))
    }

    func testMagicWithUnknownOrTruncatedV2IsMalformed() {
        XCTAssertTrue(VideoFrameMeta.hasMagic(Data([0x53, 0x4D, 0x99, 0])))
        XCTAssertNil(VideoFrameMeta.parse(Data([0x53, 0x4D, 0x99, 0])))
        XCTAssertTrue(VideoFrameMeta.hasMagic(Data([0x53, 0x4D, 0x02, 0])))
        XCTAssertNil(VideoFrameMeta.parse(Data([0x53, 0x4D, 0x02, 0])))
    }

    func testAnnexBWithoutMetaIsNotParsed() {
        // A legacy sender's Annex-B (starts 00 00 00 01) must NEVER sniff as meta.
        let legacy = Data([0x00, 0x00, 0x00, 0x01, 0x67, 0xAA])
        XCTAssertFalse(VideoFrameMeta.hasMagic(legacy))
        XCTAssertNil(VideoFrameMeta.parse(legacy))
        XCTAssertNil(VideoFrameMeta.parse(Data()))        // empty
        XCTAssertNil(VideoFrameMeta.parse(Data([0x53])))  // truncated magic
    }

    func testMetaMagicNeverCollidesWithAnnexB() {
        // The emitter guarantees start codes 00 00 00 01 — meta's first two bytes are 'S' 'M'.
        XCTAssertNotEqual(VideoFrameMeta.magic0, 0x00)
        XCTAssertNotEqual(VideoFrameMeta.magic1, 0x00)
    }

    // MARK: - UDP packetizer prefix fragmentation (meta rides fragment 0)

    func testUdpPacketizeWithPrefixFragmentsConcatenation() {
        let meta = VideoFrameMeta.encode(VideoFrameMeta.Fields(
            isSynthetic: false, isKeyframe: false, sourceFrameID: 9, captureTimeMs: 8, accessUnitSeq: 7))
        let frame = Data((0..<3000).map { UInt8($0 & 0xff) })
        let pkts = UdpVideoPacket.packetize(frame: frame, frameSeq: 1, gopEpoch: 42,
                                            isKeyframe: false, maxPayload: 1200, prefix: meta)
        // ceil((16+3000)/1200) = 3 fragments; reassembled == meta‖frame exactly.
        XCTAssertEqual(pkts.count, 3)
        let r = UdpVideoReassembler()
        r.prepareEpoch(42)
        XCTAssertNotNil(r.activatePendingEpoch())
        XCTAssertEqual(r.ingest(pkts[0]), .incomplete)
        XCTAssertEqual(r.ingest(pkts[1]), .incomplete)
        XCTAssertEqual(r.ingest(pkts[2]), .frame(meta + frame, isKeyframe: false))
    }

    func testUdpPacketizePrefixInsideSingleFragment() {
        let meta = VideoFrameMeta.encode(VideoFrameMeta.Fields(
            isSynthetic: true, isKeyframe: true, sourceFrameID: 1, captureTimeMs: 2, accessUnitSeq: 3))
        let pkts = UdpVideoPacket.packetize(frame: Data([0xAA]), frameSeq: 1, gopEpoch: 42,
                                            isKeyframe: true, prefix: meta)
        XCTAssertEqual(pkts.count, 1)
        XCTAssertEqual(pkts[0].suffix(from: pkts[0].startIndex + UdpVideoPacket.headerSize), meta + Data([0xAA]))
    }

    func testUdpPacketizeEmptyPrefixIsByteIdenticalToLegacy() {
        let frame = Data((0..<2500).map { UInt8($0 & 0xff) })
        let legacy = UdpVideoPacket.packetize(frame: frame, frameSeq: 5, gopEpoch: 42, isKeyframe: true)
        let withEmpty = UdpVideoPacket.packetize(frame: frame, frameSeq: 5, gopEpoch: 42,
                                                 isKeyframe: true, prefix: Data())
        XCTAssertEqual(legacy, withEmpty)
    }

    // MARK: - UDP viability probe packet

    func testProbeWireFormatAndParse() {
        let pkt = UdpVideoPacket.encodeProbe(token: 0x0102_0304)
        XCTAssertEqual([UInt8](pkt), [0x53, 0x50, 0x01, 0x04, 0x03, 0x02, 0x01])
        XCTAssertEqual(UdpVideoPacket.parseProbe(pkt), 0x0102_0304)
    }

    func testProbeNeverConfusedWithVideoPacket() {
        // A video packet's first byte is the version (0x02) — parseProbe must reject it, and the
        // video parser must reject a probe ('S' ≠ version 2).
        let video = UdpVideoPacket.packetize(frame: Data([1, 2, 3]), frameSeq: 1, gopEpoch: 1,
                                             isKeyframe: false)[0]
        XCTAssertNil(UdpVideoPacket.parseProbe(video))
        let probe = UdpVideoPacket.encodeProbe(token: 7)
        XCTAssertNil(UdpVideoPacket.parse(probe))
        XCTAssertNil(UdpVideoPacket.parseProbe(Data([0x53, 0x50, 0x01])))        // truncated
        XCTAssertNil(UdpVideoPacket.parseProbe(Data([0x53, 0x50, 0x99, 0, 0, 0, 0])))  // bad version
    }
}
