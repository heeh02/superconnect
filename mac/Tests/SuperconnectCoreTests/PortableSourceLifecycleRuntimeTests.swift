import XCTest
@testable import SuperconnectCore

final class PortableSourceLifecycleRuntimeTests: XCTestCase {
    func testStartStopDrainAndRestartUseMonotonicGenerations() {
        let runtime = PortableSourceLifecycleRuntime(firstGeneration: 7)
        XCTAssertTrue(PortableSourceLifecycleRuntime.usesPortableCore)
        XCTAssertEqual(runtime.apply(.startRequested), .startDrivers(generation: 7))
        XCTAssertTrue(runtime.acceptsCallback(generation: 7))
        XCTAssertEqual(runtime.apply(.stopRequested), .stopDrivers(generation: 7))
        XCTAssertFalse(runtime.acceptsCallback(generation: 7))
        XCTAssertNil(runtime.apply(.stopDrained(generation: 6)))
        XCTAssertEqual(runtime.apply(.stopDrained(generation: 7)), .stopped(generation: 7))
        XCTAssertEqual(runtime.apply(.startRequested), .startDrivers(generation: 8))
        XCTAssertFalse(runtime.acceptsCallback(generation: 7))
        XCTAssertTrue(runtime.acceptsCallback(generation: 8))
    }

    func testDuplicateStartAndStopAreTypedAndIdempotent() {
        let runtime = PortableSourceLifecycleRuntime()
        XCTAssertEqual(runtime.apply(.startRequested), .startDrivers(generation: 1))
        XCTAssertEqual(
            runtime.apply(.startRequested),
            .rejected(reason: .alreadyRunning, generation: 1)
        )
        XCTAssertEqual(runtime.apply(.stopRequested), .stopDrivers(generation: 1))
        XCTAssertNil(runtime.apply(.stopRequested))
        XCTAssertEqual(runtime.snapshot().phase, .stopping)
    }

    func testIdleStopIsTerminalWithoutStartingDrivers() {
        let runtime = PortableSourceLifecycleRuntime()
        XCTAssertEqual(runtime.apply(.stopRequested), .stopped(generation: nil))
        XCTAssertNil(runtime.apply(.stopRequested))
        XCTAssertEqual(
            runtime.snapshot(),
            PortableSourceLifecycleSnapshot(
                phase: .stopped,
                activeGeneration: nil,
                lastGeneration: 0
            )
        )
    }
}
