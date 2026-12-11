import Foundation
import XCTest
import SuperconnectCoreFFI
@testable import SuperconnectCore

final class PortableControlEnvelopeCodecTests: XCTestCase {
    func testSharedVectorsRouteOnlyActiveTypedEvents() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent(
            "shared/wire/control-envelope-v1-vectors.json"))
        let document = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let vectors = try XCTUnwrap(document["vectors"] as? [[String: Any]])
        XCTAssertEqual(vectors.count, 53)
        for vector in vectors {
            let name = try XCTUnwrap(vector["name"] as? String)
            let payload = Data(try XCTUnwrap(vector["json"] as? String).utf8)
            let event = PortableControlEnvelopeCodec.decode(payload)
            if vector["class"] as? String == "active" {
                let typed = try XCTUnwrap(event, name)
                XCTAssertEqual(typed.kind, UInt32(try XCTUnwrap(vector["kind"] as? Int)), name)
                check(vector, name, "generation", UInt32(SC_CONTROL_ENVELOPE_FIELD_GENERATION_V1),
                      typed.presence, typed.generation)
                check(vector, name, "operation", UInt32(SC_CONTROL_ENVELOPE_FIELD_OPERATION_V1),
                      typed.presence, typed.operation)
                check(vector, name, "value0", UInt32(SC_CONTROL_ENVELOPE_FIELD_VALUE0_V1),
                      typed.presence, typed.value0)
            } else {
                XCTAssertNil(event, name)
            }
        }
    }

    func testTypedPayloadProjectionsAndVideoEpochEncoder() throws {
        let caps = Data(#"{"type":"caps_update","caps":{"codecs":["h264"],"screenWidth":1920,"screenHeight":1080,"scale":2,"refreshRate":120,"pen":true}}"#.utf8)
        let value = try XCTUnwrap(PortableControlEnvelopeCodec.decodeCapsUpdate(caps))
        XCTAssertEqual(value["screenWidth"] as? UInt32, 1920)
        XCTAssertEqual(value["refreshRate"] as? UInt32, 120)
        XCTAssertEqual(value["pen"] as? Bool, true)
        XCTAssertEqual(PortableControlEnvelopeCodec.decodeText(
            Data(#"{"type":"text","text":"你好"}"#.utf8)), "你好")
        let epoch = try XCTUnwrap(PortableControlEnvelopeCodec.encodeVideoEpoch(
            UInt32.max, firstFrameSequence: 0x0102_0304))
        let event = try XCTUnwrap(PortableControlEnvelopeCodec.decode(epoch))
        XCTAssertEqual(event.kind, UInt32(SC_CONTROL_KIND_VIDEO_EPOCH_V1))
        XCTAssertEqual(event.generation, UInt64(UInt32.max))
        XCTAssertEqual(event.value0, 0x0102_0304)
    }

    private func check(
        _ vector: [String: Any], _ name: String, _ field: String, _ bit: UInt32,
        _ presence: UInt32, _ actual: UInt64
    ) {
        if let text = vector[field] as? String, let expected = UInt64(text) {
            XCTAssertNotEqual(presence & bit, 0, name)
            XCTAssertEqual(actual, expected, name)
        } else {
            XCTAssertEqual(presence & bit, 0, name)
            XCTAssertEqual(actual, 0, name)
        }
    }
}
