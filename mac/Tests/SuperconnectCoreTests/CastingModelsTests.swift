import XCTest
@testable import SuperconnectCore

final class CastingModelsTests: XCTestCase {
    func testLegacyRoleCodecIsBidirectionalAndAcceptsV3Names() {
        XCTAssertEqual(MediaRole.source.legacyWireValue, "host")
        XCTAssertEqual(MediaRole.sink.legacyWireValue, "receiver")
        XCTAssertEqual(MediaRole(legacyWireValue: "host"), .source)
        XCTAssertEqual(MediaRole(legacyWireValue: "receiver"), .sink)
        XCTAssertEqual(MediaRole(legacyWireValue: "source"), .source)
        XCTAssertEqual(MediaRole(legacyWireValue: "sink"), .sink)
        XCTAssertNil(MediaRole(legacyWireValue: "controller"))
        XCTAssertEqual(MediaRole.source.peerRole, .sink)
    }

    func testCapabilitySetRequiresEveryAxis() {
        let free = CastCapabilitySet(
            localRoles: [.source],
            projectionModes: [.extend],
            inputPolicies: [.viewOnly, .remoteControl],
            transportProfiles: [.tcp]
        )
        XCTAssertTrue(free.supports(ProjectionIntent()))
        XCTAssertFalse(free.supports(ProjectionIntent(mode: .mirror)))
        XCTAssertFalse(free.supports(ProjectionIntent(localRole: .sink)))
        XCTAssertFalse(free.supports(ProjectionIntent(transportProfile: .udpV2)))
    }

    func testProjectionIntentCodableRoundTrip() throws {
        let intent = ProjectionIntent(
            localRole: .sink,
            mode: .mirror,
            inputPolicy: .requestControl,
            transportProfile: .quic,
            sourceDisplayID: "display-2"
        )
        XCTAssertEqual(try JSONDecoder().decode(ProjectionIntent.self, from: JSONEncoder().encode(intent)), intent)
    }
}
