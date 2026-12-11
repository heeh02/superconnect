import XCTest
import AppKit
@testable import superconnect_app_standard

@MainActor
final class DashboardWorkspaceFlowTests: XCTestCase {
    func testWorkspaceIconsExistInTheShippingSystemSymbolSet() {
        for workspace in DashboardWorkspaceFlow.Workspace.allCases {
            XCTAssertNotNil(
                NSImage(systemSymbolName: workspace.icon, accessibilityDescription: nil),
                "invalid system symbol for \(workspace.rawValue): \(workspace.icon)"
            )
        }
    }

    func testDeferringSourceOnboardingKeepsSourceUsableForRestOfLaunch() {
        var flow = DashboardWorkspaceFlow()

        XCTAssertEqual(flow.workspace, .receiver)
        flow.select(.source)
        XCTAssertTrue(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ))

        flow.deferSourceOnboarding()

        XCTAssertEqual(flow.workspace, .source)
        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ))

        flow.select(.receiver)
        flow.select(.source)
        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ), "switching workspaces must not reopen a sheet the user deferred this launch")
    }

    func testReturningFromSourceOnboardingRestoresReceiverWorkspace() {
        var flow = DashboardWorkspaceFlow()
        flow.select(.source)

        flow.returnToReceiver()

        XCTAssertEqual(flow.workspace, .receiver)
        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ))
    }

    func testReceiverNeverPresentsHostPermissionOnboarding() {
        var flow = DashboardWorkspaceFlow()

        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ))

        flow.select(.source)
        flow.select(.receiver)
        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: false
        ))
    }

    func testReadyOrActiveSourceDoesNotPresentOnboarding() {
        var flow = DashboardWorkspaceFlow()
        flow.select(.source)

        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: true,
            hasActiveSourceConnection: false
        ))
        XCTAssertFalse(flow.shouldPresentSourceOnboarding(
            hostReady: false,
            hasActiveSourceConnection: true
        ))
    }
}
