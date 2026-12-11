import XCTest
@testable import superconnect_app_standard

final class DashboardSourceEmptyStateTests: XCTestCase {
    func testEmptyDeviceListGuidesConnectionInsteadOfSelection() {
        let content = SourceDetailPlaceholderContent.resolve(hasDevices: false)

        XCTAssertEqual(content.systemImage, "cable.connector.horizontal")
        XCTAssertEqual(content.title, "连接一台设备")
        XCTAssertEqual(content.detail, "使用数据线连接，或在左下角输入设备 IP")
    }

    func testNonemptyDeviceListWithoutSelectionKeepsSelectionPrompt() {
        let content = SourceDetailPlaceholderContent.resolve(hasDevices: true)

        XCTAssertEqual(content.systemImage, "sidebar.left")
        XCTAssertEqual(content.title, "选择一台设备")
        XCTAssertEqual(content.detail, "从左侧选择设备，查看状态并连接")
    }
}
