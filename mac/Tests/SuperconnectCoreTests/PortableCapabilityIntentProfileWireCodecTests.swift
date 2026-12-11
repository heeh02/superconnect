import Foundation
@testable import SuperconnectCore
import XCTest
final class PortableCapabilityIntentProfileWireCodecTests: XCTestCase {
    private struct File: Decodable { let validVectors: [Valid]; let invalidVectors: [Invalid] }
    private struct Valid: Decodable { let name: String; let canonicalJson: String; let expected: Expected }
    private struct Invalid: Decodable { let name: String; let json: String }
    private struct Expected: Decodable { let generation: String; let senderRole: UInt8; let capabilityBits: String }

    func testSharedProfileVectorsRoundTripAsPeerFacts() throws {
        for vector in try vectors().validVectors {
            let message = try PortableCapabilityIntentProfileWireCodec.decode(Data(vector.canonicalJson.utf8))
            let outbound = PortableCapabilityIntentProductAdvertisement(
                generation: message.generation,
                senderRole: message.senderRole,
                productProfile: .init(validated: message.peerProfile.axes))
            XCTAssertEqual(try PortableCapabilityIntentProfileWireCodec.encode(outbound), vector.canonicalJson, vector.name)
            XCTAssertEqual(String(message.generation), vector.expected.generation, vector.name); XCTAssertEqual(message.senderRole.rawValue, vector.expected.senderRole, vector.name)
            XCTAssertEqual(String(message.capabilityBits), vector.expected.capabilityBits, vector.name)
        }
        let invalid = PortableCapabilityIntentProductAdvertisement(generation: 0,
            senderRole: .source, productProfile: .init(exact: .init(.legacyV1)))
        XCTAssertThrowsError(try PortableCapabilityIntentProfileWireCodec.encode(invalid)) {
            XCTAssertEqual($0 as? PortableCapabilityIntentProfileWireError, .invariantViolation)
        }
    }
    func testSharedInvalidProfileVectorsFailClosed() throws {
        for vector in try vectors().invalidVectors {
            XCTAssertThrowsError(try PortableCapabilityIntentProfileWireCodec.decode(
                Data(vector.json.utf8)), vector.name) {
                XCTAssertEqual($0 as? PortableCapabilityIntentProfileWireError, .invalidValue)
            }
        }
    }
    private func vectors() throws -> File {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(
            File.self,
            from: Data(contentsOf: root.appendingPathComponent(
                "proto/capability-intent-profile-v2-vectors.json"
            ))
        )
    }
}
