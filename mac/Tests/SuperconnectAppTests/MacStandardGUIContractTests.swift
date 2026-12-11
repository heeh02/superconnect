import XCTest
@testable import superconnect_app_standard

final class MacStandardGUIContractTests: XCTestCase {
    func testReceiverWorkspaceFullscreenIsHostImplementedWithoutDeviceClaim() {
        XCTAssertEqual(MacStandardGUIContract.receiverFullscreenStatus, "IMPLEMENTED")
        XCTAssertTrue(MacStandardGUIContract.receiverFullscreenReason.contains("device evidence remains pending"))
    }

    func testFullscreenExitControlRequiresTrailingEdgeApproach() {
        XCTAssertFalse(
            MacStandardGUIContract.shouldRevealReceiverFullscreenExitControl(
                pointerX: 500,
                width: 1_000
            )
        )
        XCTAssertTrue(
            MacStandardGUIContract.shouldRevealReceiverFullscreenExitControl(
                pointerX: 910,
                width: 1_000
            )
        )
        XCTAssertFalse(
            MacStandardGUIContract.shouldRevealReceiverFullscreenExitControl(
                pointerX: .nan,
                width: 1_000
            )
        )
    }
}
