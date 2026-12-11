import XCTest
@testable import superconnect_app_standard

final class AppWindowTitleTests: XCTestCase {
    func testDisplayNameWinsForWindowTitle() {
        XCTAssertEqual(
            AppWindowTitle.resolve(infoDictionary: [
                "CFBundleDisplayName": "Superconnect",
                "CFBundleName": "superconnect",
            ]),
            "Superconnect"
        )
    }

    func testWindowTitleFallsBackThroughBundleNameAndProductDefault() {
        XCTAssertEqual(
            AppWindowTitle.resolve(infoDictionary: [
                "CFBundleDisplayName": "  ",
                "CFBundleName": "superconnect",
            ]),
            "superconnect"
        )
        XCTAssertEqual(AppWindowTitle.resolve(infoDictionary: nil), "Superconnect")
    }
}
