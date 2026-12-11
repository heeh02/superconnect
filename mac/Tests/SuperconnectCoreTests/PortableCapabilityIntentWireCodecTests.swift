import Foundation
@testable import SuperconnectCore
import XCTest
final class PortableCapabilityIntentWireCodecTests: XCTestCase {
    private struct File: Decodable { let validVectors: [Valid]; let invalidVectors: [Invalid] }
    private struct Valid: Decodable { let name: String; let canonicalJson: String; let expected: Expected }
    private struct Invalid: Decodable { let name: String; let json: String }
    private struct Expected: Decodable {
        let kind: UInt8; let generation: String
        let offererRole: UInt8; let selectorRole: UInt8; let localRole: UInt8
        let sourceTopology: UInt8; let sinkPresentation: UInt8; let inputPolicy: UInt8
        let transportPreference: UInt8; let topology: UInt8
    }
    func testSharedValidVectorsRoundTripThroughCanonicalABI() throws {
        for vector in try vectors().validVectors {
            let message = try PortableCapabilityIntentWireCodec.decode(Data(vector.canonicalJson.utf8))
            XCTAssertEqual(try PortableCapabilityIntentWireCodec.encode(message), vector.canonicalJson, vector.name)
            XCTAssertEqual(message.kind.rawValue, vector.expected.kind, vector.name); XCTAssertEqual(String(message.generation), vector.expected.generation, vector.name)
            XCTAssertEqual(message.offererRole.rawValue, vector.expected.offererRole, vector.name); XCTAssertEqual(message.selectorRole.rawValue, vector.expected.selectorRole, vector.name)
            XCTAssertEqual(message.resolvedIntent.localRole.rawValue, vector.expected.localRole, vector.name); XCTAssertEqual(message.resolvedIntent.sourceTopology.rawValue, vector.expected.sourceTopology, vector.name)
            XCTAssertEqual(message.resolvedIntent.sinkPresentation.rawValue, vector.expected.sinkPresentation, vector.name); XCTAssertEqual(message.resolvedIntent.inputPolicy.rawValue, vector.expected.inputPolicy, vector.name)
            XCTAssertEqual(message.resolvedIntent.transportPreference.rawValue, vector.expected.transportPreference, vector.name); XCTAssertEqual(message.resolvedIntent.topology.rawValue, vector.expected.topology, vector.name)
        }
        let invalid = PortableCapabilityIntentMessage(kind: .offer, generation: 0,
            negotiationVersion: 2, offererRole: .source, selectorRole: .sink,
            projection: .extend, transport: .reliable, resolvedIntent: .init(.legacyV1))
        XCTAssertThrowsError(try PortableCapabilityIntentWireCodec.encode(invalid)) {
            XCTAssertEqual($0 as? PortableCapabilityIntentWireError, .invariantViolation)
        }
    }
    func testSharedInvalidVectorsFailClosed() throws {
        for vector in try vectors().invalidVectors {
            XCTAssertThrowsError(try PortableCapabilityIntentWireCodec.decode(
                Data(vector.json.utf8)), vector.name) {
                XCTAssertEqual($0 as? PortableCapabilityIntentWireError, .invalidValue)
            }
        }
    }
    private func vectors() throws -> File {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(
            File.self,
            from: Data(contentsOf: root.appendingPathComponent("proto/capability-intent-v2-vectors.json"))
        )
    }
}
