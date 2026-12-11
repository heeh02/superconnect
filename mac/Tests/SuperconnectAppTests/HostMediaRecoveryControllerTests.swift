import SuperconnectCore
import XCTest
@testable import superconnect_app_standard

final class HostMediaRecoveryControllerTests: XCTestCase {
    func testLocalCompletionAndAcceptanceNeverResumeBeforeOutput() {
        var events: [String] = []
        let controller = HostMediaRecoveryController()
        controller.configure(.init(
            pauseAuxiliary: { _, _ in events.append("pause") },
            requestReliableAnchor: { _, _, attempt in events.append("request\(attempt)") },
            submitReliableAnchor: { _ in events.append("submit") },
            armTimeout: { _, _, timer, _ in events.append("arm\(timer)") },
            cancelTimeout: { timer in events.append("cancel\(timer)") },
            resumeAuxiliary: { _ in events.append("resume") },
            fallbackReliable: { _ in events.append("fallback") },
            recovered: { _ in events.append("recovered") },
            failedClosed: { events.append("failed:\($0)") }))
        XCTAssertTrue(controller.begin(generation: 77))

        controller.lossDetected(generation: 77)
        let identity = PortableRecoveryIdentity(generation: 77, recoveryID: 1, sourceFrameID: 801)
        controller.anchorPrepared(identity)
        controller.localSubmitted(identity)
        controller.receiverAccepted(identity)
        XCTAssertEqual(events, ["pause", "request1", "arm1", "submit"])

        controller.receiverOutput(identity)
        XCTAssertEqual(events, [
            "pause", "request1", "arm1", "submit", "cancel1", "resume", "recovered",
        ])
        controller.receiverOutput(identity)
        XCTAssertEqual(events.filter { $0 == "resume" }.count, 1)
    }

    func testRouteUnavailableFailsClosedToReliableTransport() {
        var fallback: PortableMediaRecoveryFallback?
        let controller = HostMediaRecoveryController()
        controller.configure(.init(
            pauseAuxiliary: { _, _ in }, requestReliableAnchor: { _, _, _ in },
            submitReliableAnchor: { _ in }, armTimeout: { _, _, _, _ in },
            cancelTimeout: { _ in }, resumeAuxiliary: { _ in },
            fallbackReliable: { fallback = $0 }, recovered: { _ in },
            failedClosed: { _ in }))
        XCTAssertTrue(controller.begin(generation: 10))
        controller.lossDetected(generation: 10)
        controller.routeUnavailable(generation: 10)
        XCTAssertEqual(fallback, .routeUnavailable)
        XCTAssertFalse(controller.snapshot()?.auxiliaryActive ?? true)
    }
}
