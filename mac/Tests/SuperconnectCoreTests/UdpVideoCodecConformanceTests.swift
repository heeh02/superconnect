import XCTest
@testable import SuperconnectCore
@testable import SuperconnectPrivateUdp

/// Cross-language conformance for the private Supporter UDP video packetizer (private branch only): Swift's
/// `UdpVideoPacket` must produce + reassemble exactly the golden vectors in proto/vectors-private.json
/// — the same file the ArkTS runner (proto/conformance/udp-private-conformance.mjs) asserts, so the
/// Mac sender and the tablet receiver can never silently diverge on the wire.
final class UdpVideoCodecConformanceTests: XCTestCase {

    struct VectorFile: Decodable { let udpVideoHeaderSize: Int; let udpVideoVectors: [Vector] }
    struct Vector: Decodable {
        let name: String; let frameHex: String; let frameSeq: UInt32; let gopEpoch: UInt32
        let keyframe: Bool; let maxPayload: Int; let packetsHex: [String]
    }

    private func loadVectors() throws -> VectorFile {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()  // SuperconnectCoreTests
            .deletingLastPathComponent()  // Tests
            .deletingLastPathComponent()  // mac
            .deletingLastPathComponent()  // superconnect (repo root)
            .appendingPathComponent("proto/vectors-private.json")
        return try JSONDecoder().decode(VectorFile.self, from: Data(contentsOf: url))
    }

    func testHeaderSizeMatchesGolden() throws {
        XCTAssertEqual(UdpVideoPacket.headerSize, try loadVectors().udpVideoHeaderSize)
    }

    func testPacketizeMatchesGolden() throws {
        for v in try loadVectors().udpVideoVectors {
            let pkts = UdpVideoPacket.packetize(frame: Data(hexString: v.frameHex),
                                                frameSeq: v.frameSeq, gopEpoch: v.gopEpoch,
                                                isKeyframe: v.keyframe,
                                                maxPayload: v.maxPayload)
            XCTAssertEqual(pkts.map { $0.hexEncodedString }, v.packetsHex, "packetize mismatch for \(v.name)")
        }
    }

    func testReassembleGoldenPackets() throws {
        for v in try loadVectors().udpVideoVectors {
            let r = UdpVideoReassembler()
            r.prepareEpoch(v.gopEpoch)
            XCTAssertNotNil(r.activatePendingEpoch())
            var out: UdpVideoReassembler.Output = .incomplete
            for ph in v.packetsHex { out = r.ingest(Data(hexString: ph)) }
            XCTAssertEqual(out, .frame(Data(hexString: v.frameHex), isKeyframe: v.keyframe),
                           "reassemble mismatch for \(v.name)")
        }
    }
}
