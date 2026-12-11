#if SC_RUST_SESSION_TESTS
import XCTest
@testable import SuperconnectCore

final class PortableMediaRecoveryRuntimeTests: XCTestCase {
    func testReceiverOutputIsTheOnlyAuxiliaryResumeBarrier() throws {
        XCTAssertTrue(PortableMediaRecoveryRuntime.hasActiveABI)
        let runtime = try PortableMediaRecoveryRuntime(
            generation: 9, maxAttempts: 2, firstRecoveryID: 41, firstTimerID: 71)

        let started = try runtime.apply(.lossDetected(generation: 9))
        XCTAssertEqual(started, [
            .pauseAuxiliary(generation: 9, recoveryID: 41),
            .requestReliableAnchor(generation: 9, recoveryID: 41, attempt: 1),
            .armTimeout(generation: 9, recoveryID: 41, timerID: 71, attempt: 1),
        ])
        let identity = PortableRecoveryIdentity(generation: 9, recoveryID: 41, sourceFrameID: 301)
        XCTAssertEqual(try runtime.apply(.anchorPrepared(identity)), [.submitReliableAnchor(identity)])
        XCTAssertEqual(try runtime.apply(.localSubmitted(identity)), [])
        XCTAssertEqual(try runtime.snapshot().state, 4)
        XCTAssertFalse(try runtime.snapshot().auxiliaryActive)

        XCTAssertEqual(try runtime.apply(.receiverAccepted(identity)), [])
        XCTAssertEqual(try runtime.snapshot().state, 5)
        XCTAssertEqual(try runtime.apply(.receiverOutput(identity)), [
            .cancelTimeout(generation: 9, recoveryID: 41, timerID: 71),
            .resumeAuxiliary(identity),
            .notifyRecovered(identity),
        ])
        XCTAssertEqual(try runtime.snapshot().state, 1)
        XCTAssertTrue(try runtime.snapshot().auxiliaryActive)
    }

    func testStaleDuplicateAndOutOfOrderObservationsAreIdempotent() throws {
        let runtime = try PortableMediaRecoveryRuntime(generation: 15)
        _ = try runtime.apply(.lossDetected(generation: 15))
        let expected = PortableRecoveryIdentity(generation: 15, recoveryID: 1, sourceFrameID: 99)
        let stale = PortableRecoveryIdentity(generation: 14, recoveryID: 1, sourceFrameID: 99)
        XCTAssertEqual(try runtime.apply(.receiverOutput(expected)), [])
        XCTAssertEqual(try runtime.apply(.anchorPrepared(expected)), [.submitReliableAnchor(expected)])
        XCTAssertEqual(try runtime.apply(.receiverAccepted(stale)), [])
        XCTAssertEqual(try runtime.apply(.localSubmitted(expected)), [])
        XCTAssertEqual(try runtime.apply(.receiverAccepted(expected)), [])
        XCTAssertEqual(try runtime.apply(.receiverAccepted(expected)), [])
        XCTAssertEqual(try runtime.apply(.receiverOutput(stale)), [])
        XCTAssertEqual(try runtime.apply(.receiverOutput(expected)).filter {
            if case .resumeAuxiliary = $0 { return true }
            return false
        }.count, 1)
        XCTAssertEqual(try runtime.apply(.receiverOutput(expected)), [])
    }

    func testTimeoutsRetryWithinBoundThenFallBackReliably() throws {
        let runtime = try PortableMediaRecoveryRuntime(
            generation: 21, maxAttempts: 2, firstRecoveryID: 5, firstTimerID: 8)
        _ = try runtime.apply(.lossDetected(generation: 21))
        let retry = try runtime.apply(.timeout(generation: 21, recoveryID: 5, timerID: 8))
        XCTAssertEqual(retry, [
            .requestReliableAnchor(generation: 21, recoveryID: 5, attempt: 2),
            .armTimeout(generation: 21, recoveryID: 5, timerID: 9, attempt: 2),
        ])
        XCTAssertEqual(try runtime.apply(.timeout(generation: 21, recoveryID: 5, timerID: 8)), [])
        XCTAssertEqual(try runtime.apply(.timeout(generation: 21, recoveryID: 5, timerID: 9)), [
            .fallbackReliable(generation: 21, recoveryID: 5, reason: .attemptsExhausted),
        ])
        XCTAssertEqual(try runtime.snapshot().state, 6)
        XCTAssertFalse(try runtime.snapshot().auxiliaryActive)
    }
}
#endif
