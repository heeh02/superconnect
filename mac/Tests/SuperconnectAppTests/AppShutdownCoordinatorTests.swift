import XCTest
@testable import superconnect_app_standard

private final class ShutdownLockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    func read() -> Value {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func mutate(_ body: (inout Value) -> Void) {
        lock.lock()
        body(&stored)
        lock.unlock()
    }
}

@MainActor
final class AppShutdownCoordinatorTests: XCTestCase {
    func testReentrantShutdownRunsImmediateAndDeferredStopExactlyOnce() {
        let coordinator = AppShutdownCoordinator(totalDeadline: 1)
        let immediateStops = ShutdownLockedValue(0)
        let deferredStops = ShutdownLockedValue(0)
        let cleanupEntered = expectation(description: "cleanup entered")
        let completed = expectation(description: "shutdown completed")
        let releaseCleanup = DispatchSemaphore(value: 0)

        let first = coordinator.begin(
            stopImmediate: { immediateStops.mutate { $0 += 1 } },
            takeDeferredWork: {
                [AppShutdownWork(label: "internal-stop") {
                    deferredStops.mutate { $0 += 1 }
                    cleanupEntered.fulfill()
                    _ = releaseCleanup.wait(timeout: .now() + 1)
                }]
            },
            completion: { completed.fulfill() }
        )
        wait(for: [cleanupEntered], timeout: 1)

        let reentrant = coordinator.begin(
            stopImmediate: { immediateStops.mutate { $0 += 1 } },
            takeDeferredWork: {
                [AppShutdownWork(label: "must-not-run") {
                    deferredStops.mutate { $0 += 1 }
                }]
            },
            completion: { XCTFail("reentrant request must not install another completion") }
        )

        XCTAssertEqual(first, .started)
        XCTAssertEqual(reentrant, .alreadyRunning)
        releaseCleanup.signal()
        wait(for: [completed], timeout: 1)
        XCTAssertEqual(immediateStops.read(), 1)
        XCTAssertEqual(deferredStops.read(), 1)

        let afterCompletion = coordinator.begin(
            stopImmediate: { immediateStops.mutate { $0 += 1 } },
            takeDeferredWork: { [] },
            completion: { XCTFail("completed shutdown must remain terminal") }
        )
        XCTAssertEqual(afterCompletion, .alreadyFinished)
        XCTAssertEqual(immediateStops.read(), 1)
    }

    func testBeginReturnsWithinOneHundredMillisecondsWithoutWaitingForSlowCleanup() {
        let coordinator = AppShutdownCoordinator(totalDeadline: 1)
        let cleanupEntered = expectation(description: "slow cleanup entered")
        let completed = expectation(description: "shutdown completed")
        let releaseCleanup = DispatchSemaphore(value: 0)

        let startedAt = ProcessInfo.processInfo.systemUptime
        let result = coordinator.begin(
            stopImmediate: {},
            takeDeferredWork: {
                [AppShutdownWork(label: "slow-cleanup") {
                    cleanupEntered.fulfill()
                    _ = releaseCleanup.wait(timeout: .now() + 1)
                }]
            },
            completion: { completed.fulfill() }
        )
        let returnedAfter = ProcessInfo.processInfo.systemUptime - startedAt

        XCTAssertEqual(result, .started)
        XCTAssertLessThan(returnedAfter, 0.1)
        wait(for: [cleanupEntered], timeout: 1)
        releaseCleanup.signal()
        wait(for: [completed], timeout: 1)
    }

    func testTotalDeadlineCompletesWhileSlowTunnelIsStillBlocked() {
        let coordinator = AppShutdownCoordinator(totalDeadline: 0.03)
        let tunnelEntered = expectation(description: "slow tunnel entered")
        let tunnelFinished = expectation(description: "slow tunnel finished")
        let completed = expectation(description: "deadline completed shutdown")
        let releaseTunnel = DispatchSemaphore(value: 0)
        let completionCount = ShutdownLockedValue(0)

        _ = coordinator.begin(
            stopImmediate: {},
            takeDeferredWork: {
                [AppShutdownWork(label: "slow-tunnel") {
                    tunnelEntered.fulfill()
                    _ = releaseTunnel.wait(timeout: .now() + 1)
                    tunnelFinished.fulfill()
                }]
            },
            completion: {
                completionCount.mutate { $0 += 1 }
                completed.fulfill()
            }
        )

        wait(for: [tunnelEntered, completed], timeout: 0.5)
        XCTAssertEqual(completionCount.read(), 1)
        releaseTunnel.signal()
        wait(for: [tunnelFinished], timeout: 1)
        Thread.sleep(forTimeInterval: 0.05)
        XCTAssertEqual(completionCount.read(), 1, "late work completion must not finish shutdown twice")
    }

    func testTotalDeadlineCompletesWhileSynchronousTopologyRestoreIsBlocked() {
        let coordinator = AppShutdownCoordinator(totalDeadline: 0.03)
        let restoreEntered = expectation(description: "topology restore entered")
        let completed = expectation(description: "deadline completed shutdown")
        let releaseRestore = DispatchSemaphore(value: 0)

        _ = coordinator.begin(
            stopImmediate: {},
            takeDeferredWork: {
                [AppShutdownWork(label: "primary-display-restore") {
                    restoreEntered.fulfill()
                    _ = releaseRestore.wait(timeout: .now() + 1)
                }]
            },
            completion: { completed.fulfill() }
        )

        wait(for: [restoreEntered, completed], timeout: 0.5)
        releaseRestore.signal()
    }

    func testImmediateDiscoveryAndObserverStopsPrecedeDeferredCleanup() {
        let coordinator = AppShutdownCoordinator(totalDeadline: 1)
        let trace = ShutdownLockedValue([String]())
        let completed = expectation(description: "shutdown completed")

        _ = coordinator.begin(
            stopImmediate: {
                trace.mutate {
                    $0.append("discovery")
                    $0.append("observer")
                }
            },
            takeDeferredWork: {
                [AppShutdownWork(label: "source") {
                    trace.mutate { $0.append("source") }
                }]
            },
            completion: { completed.fulfill() }
        )

        wait(for: [completed], timeout: 1)
        XCTAssertEqual(trace.read(), ["discovery", "observer", "source"])
    }
}
