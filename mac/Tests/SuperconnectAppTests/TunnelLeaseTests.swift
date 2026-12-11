import XCTest
@testable import superconnect_app_standard

final class TunnelLeaseTests: XCTestCase {
    func testCloseInvalidatesInFlightOpen() {
        let lease = TunnelLease<String>()
        let generation = lease.beginOpen().generation

        XCTAssertNil(lease.invalidate())
        XCTAssertFalse(lease.install("forward", generation: generation))
    }

    func testNewGenerationReturnsReplacedForwardForCleanup() {
        let lease = TunnelLease<String>()
        let first = lease.beginOpen().generation
        XCTAssertTrue(lease.install("old", generation: first))

        let second = lease.beginOpen()

        XCTAssertEqual(second.replaced, "old")
        XCTAssertTrue(lease.install("new", generation: second.generation))
        XCTAssertEqual(lease.invalidate(), "new")
    }

    func testRetryScheduleIsCapped() {
        XCTAssertEqual(TunnelRetrySchedule.delay(attempt: 0), 1.5)
        XCTAssertEqual(TunnelRetrySchedule.delay(attempt: 1), 3)
        XCTAssertEqual(TunnelRetrySchedule.delay(attempt: 2), 6)
        XCTAssertEqual(TunnelRetrySchedule.delay(attempt: 20), 10)
    }
}
