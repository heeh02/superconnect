import Foundation
import XCTest
@testable import SuperconnectCore

final class PortableSessionHelloWireCodecTests: XCTestCase {
    func testHelloRoundTripsThroughCanonicalRustWire() throws {
        var value = PortableSessionHelloMessage(kind: .hello, legacyRole: "mac", peerID: "sender")
        value.authVersion = 1
        value.recordVersion = 1
        value.capabilityVersion = 1
        value.capabilityIntentVersion = 2
        value.frameMetaVersion = 2
        value.udpVideoVersion = 2
        value.platform = "macos"
        value.deviceName = "工作室 Mac"
        value.supportedRoles = [.source]
        value.desiredRole = .source
        value.projection = .extend
        value.enrollmentKey = Data(repeating: 7, count: 65)
        var caps = PortableSessionHelloCaps()
        caps.maxWidth = 3_840
        caps.maxHeight = 2_160
        caps.hidpi = true
        value.caps = caps

        let wire = try PortableSessionHelloWireCodec.encode(value)
        XCTAssertEqual(try PortableSessionHelloWireCodec.decode(wire), value)
        XCTAssertTrue(String(decoding: wire, as: UTF8.self).contains("工作室 Mac"))
    }

    func testHelloAckRoundTripsChallengeAndReceiverCapabilities() throws {
        var value = PortableSessionHelloMessage(kind: .helloAck, legacyRole: "pad", peerID: "sink")
        value.authVersion = 1
        value.recordVersion = 1
        value.capabilityVersion = 1
        value.capabilityIntentVersion = 2
        value.frameMetaVersion = 2
        value.mediaRecoveryVersion = 1
        value.udpVideoVersion = 2
        value.udpVideoPort = 8_890
        value.platform = "ipados"
        value.supportedRoles = [.sink]
        value.acceptedRole = .sink
        value.challenge = Data(repeating: 8, count: 32)
        value.needsPairing = true
        value.enrollmentKey = Data(repeating: 9, count: 65)
        var caps = PortableSessionHelloCaps()
        caps.codecs = 3
        caps.screenWidth = 2_560
        caps.screenHeight = 1_600
        caps.scale = 2
        caps.refreshRate = 120
        caps.pen = true
        value.caps = caps

        let wire = try PortableSessionHelloWireCodec.encode(value)
        XCTAssertEqual(try PortableSessionHelloWireCodec.decode(wire), value)
    }
}
