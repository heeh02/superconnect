import XCTest
import SuperconnectBaselineEntitlement

final class EntitlementProviderTests: XCTestCase {
    func testStandardProviderStartsLockedWithoutACommercialGrant() {
        let provider = StandardEntitlementProvider()
        XCTAssertEqual(provider.current, .locked)
        XCTAssertFalse(provider.current.castingAuthorized)
        XCTAssertFalse(provider.current.mirrorDisplay)
        XCTAssertFalse(provider.current.lowLatency)
        XCTAssertFalse(provider.current.primaryDisplay)
        XCTAssertFalse(provider.current.symmetricRoles)
    }

    func testSupporterAndAllDeviceCapabilityProjection() {
        XCTAssertTrue(Entitlements.supporter.castingAuthorized)
        XCTAssertTrue(Entitlements.supporter.lowLatency)
        XCTAssertTrue(Entitlements.supporter.primaryDisplay)
        XCTAssertFalse(Entitlements.supporter.symmetricRoles)
        XCTAssertTrue(Entitlements.allDevice.castingAuthorized)
        XCTAssertTrue(Entitlements.allDevice.symmetricRoles)
    }
}
