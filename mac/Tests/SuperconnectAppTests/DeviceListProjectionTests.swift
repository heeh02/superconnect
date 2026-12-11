import XCTest
@testable import superconnect_app_standard

final class DeviceListProjectionTests: XCTestCase {
    private func device(_ id: String, _ name: String) -> Device {
        Device(
            id: id,
            name: name,
            transport: .wired,
            capabilities: .canReceive,
            endpoint: .wiredHdc(serial: id, port: 8888)
        )
    }

    func testManagedDeviceSurvivesDiscoveryFlap() {
        let retained = device("pad-1", "MatePad")

        XCTAssertEqual(
            DeviceListProjection.merge(discovered: [], managed: [retained]),
            [retained]
        )
    }

    func testFreshDiscoveryWinsMetadataForSameID() {
        let old = device("pad-1", "Old")
        let fresh = device("pad-1", "HUAWEI MatePad Pro")

        XCTAssertEqual(
            DeviceListProjection.merge(discovered: [fresh], managed: [old]),
            [fresh]
        )
    }

    func testManagedDeviceDisappearsAfterConnectionEndsDuringDiscoveryGap() {
        let retained = device("pad-1", "MatePad")
        var projection = DeviceListProjection()
        projection.updateDiscovered([])

        XCTAssertEqual(projection.devices(managed: [retained]), [retained])
        XCTAssertEqual(projection.devices(managed: []), [])
    }
}
