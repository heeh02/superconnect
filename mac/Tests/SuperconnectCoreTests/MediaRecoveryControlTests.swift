import Foundation
import XCTest
@testable import SuperconnectCore

final class MediaRecoveryControlTests: XCTestCase {
    private let identity = PortableRecoveryIdentity(
        generation: 0xFEDC_BA98_7654_3210,
        recoveryID: 0xFFFF_FFFF_0000_0001,
        sourceFrameID: 0x89AB_CDEF)

    func testHighBitIdentityRoundTripsWithoutJSONPrecisionLoss() throws {
        for type in [MediaRecoveryControlType.anchor, .accepted, .output] {
            let control = MediaRecoveryControl(type: type, identity: identity)
            let bytes = try JSONSerialization.data(withJSONObject: control.object)
            let object = try XCTUnwrap(
                JSONSerialization.jsonObject(with: bytes) as? [String: Any])
            XCTAssertEqual(MediaRecoveryControl(object: object, expected: type), control)
        }
    }

    func testMacControlObjectsMatchCrossPlatformGoldenVector() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("proto/media-recovery-v1.json")
        let root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        let controls = try XCTUnwrap(root["controls"] as? [[String: Any]])
        XCTAssertEqual(controls.count, 3)
        for (index, type) in [MediaRecoveryControlType.anchor, .accepted, .output].enumerated() {
            let decoded = try XCTUnwrap(MediaRecoveryControl(object: controls[index], expected: type))
            XCTAssertEqual(decoded.identity, identity)
            XCTAssertTrue(NSDictionary(dictionary: decoded.object).isEqual(to: controls[index]))
        }
    }

    func testParserRejectsZeroFractionBooleanAndWrongMessageType() {
        var object = MediaRecoveryControl(type: .anchor, identity: identity).object
        object["streamGenerationHi"] = true
        XCTAssertNil(MediaRecoveryControl(object: object, expected: .anchor))

        object = MediaRecoveryControl(type: .anchor, identity: identity).object
        object["recoveryIdLo"] = 1.5
        XCTAssertNil(MediaRecoveryControl(object: object, expected: .anchor))

        object = MediaRecoveryControl(type: .anchor, identity: identity).object
        object["sourceFrameId"] = 0
        XCTAssertNil(MediaRecoveryControl(object: object, expected: .anchor))

        object = MediaRecoveryControl(type: .anchor, identity: identity).object
        XCTAssertNil(MediaRecoveryControl(object: object, expected: .output))
    }

    func testKeyframeRequestUsesCanonicalRustWireAndRejectsUnknownReasons() throws {
        let reasons: [KeyframeRequestReason] = [
            .unspecified, .udpGap, .udpReassemblyOverflow, .udpAuth, .decoderBacklog,
            .decoderInputFailure, .decoderNotReady, .decoderError, .configRearm,
        ]
        for reason in reasons {
            let control = KeyframeRequestControl(reason: reason)
            let payload = try XCTUnwrap(control.wirePayload)
            XCTAssertEqual(KeyframeRequestControl(wirePayload: payload), control)
        }
        XCTAssertEqual(KeyframeRequestControl().wirePayload,
                       Data(#"{"type":"request_keyframe"}"#.utf8))
        XCTAssertNil(KeyframeRequestControl(wirePayload:
            Data(#"{"type":"request_keyframe","reason":"other"}"#.utf8)))
    }
}
