import Foundation
import SuperconnectCore
@testable import superconnect_app_standard
import XCTest

final class HostMediaLedgerDriverTests: XCTestCase {
    private final class FailureCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0

        func increment() { lock.lock(); count += 1; lock.unlock() }
        var value: Int { lock.lock(); defer { lock.unlock() }; return count }
    }

    func testConcurrentPlatformCallbacksRemainSerializedAndConserved() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver(maxPending: 256)
        let failures = FailureCounter()

        DispatchQueue.concurrentPerform(iterations: 128) { index in
            let allocation = ledger.record(
                sourceFrameID: UInt64(index + 1),
                encodedBytes: index + 1,
                encodedAt: UInt64(index + 100)
            )
            guard case .pending(let ticket) = allocation else {
                failures.increment()
                return
            }
            let terminal: PortableMediaTerminal = index.isMultiple(of: 2)
                ? .reliableSubmitted : .auxiliarySubmitted
            if ledger.settle(ticket, as: terminal) != .recorded {
                failures.increment()
            }
        }

        XCTAssertEqual(failures.value, 0)
        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertEqual(snapshot.encoded, 128)
        XCTAssertEqual(snapshot.reliableSubmitted, 64)
        XCTAssertEqual(snapshot.auxiliarySubmitted, 64)
        XCTAssertEqual(snapshot.pending, 0)
        XCTAssertTrue(snapshot.isConserved)
    }

    func testTcpSuccessFailureCancelAndUdpRouteHaveOneTerminalEach() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver(maxPending: 8)
        let success = try pending(ledger.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        let failure = try pending(ledger.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200))
        let cancel = try pending(ledger.record(sourceFrameID: 3, encodedBytes: 30, encodedAt: 300))
        let udp = try pending(ledger.record(sourceFrameID: 4, encodedBytes: 40, encodedAt: 400))

        XCTAssertEqual(ledger.settleReliable(success, completion: .current(.submitted)), .recorded)
        XCTAssertEqual(ledger.settleReliable(failure, completion: .current(.failed)), .recorded)
        XCTAssertEqual(ledger.settleReliable(cancel, completion: .current(.cancelled)), .recorded)
        XCTAssertEqual(ledger.settle(udp, as: .auxiliarySubmitted), .recorded)

        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertEqual(snapshot.encoded, 4)
        XCTAssertEqual(snapshot.reliableSubmitted, 1)
        XCTAssertEqual(snapshot.auxiliarySubmitted, 1)
        XCTAssertEqual(snapshot.dropped, 2)
        XCTAssertEqual(snapshot.pending, 0)
        XCTAssertTrue(snapshot.isConserved)
        XCTAssertEqual(ledger.droppedCount(for: .routeUnavailable), 1)
        XCTAssertEqual(ledger.droppedCount(for: .disconnected), 1)
    }

    func testPreRouteDropAndStaleCompletionCannotDoubleTerminate() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver(maxPending: 4)
        let staleProducer = try pending(
            ledger.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        XCTAssertEqual(ledger.settle(staleProducer, as: .dropped(.staleProducer)), .recorded)

        let oldSend = try pending(ledger.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200))
        XCTAssertTrue(ledger.advance(.reconfigured))
        XCTAssertEqual(ledger.settleReliable(oldSend, completion: .stale), .alreadySettled)

        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertEqual(snapshot.encoded, 2)
        XCTAssertEqual(snapshot.dropped, 2)
        XCTAssertEqual(snapshot.pending, 0)
        XCTAssertTrue(snapshot.isConserved)
        XCTAssertEqual(ledger.droppedCount(for: .staleProducer), 1)
        XCTAssertEqual(ledger.droppedCount(for: .reconfigured), 1)
    }

    func testResetReconfigureAndDisconnectDrainPendingWithExactReasons() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver(maxPending: 4)
        _ = try pending(ledger.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        XCTAssertTrue(ledger.advance(.sessionReset))
        _ = try pending(ledger.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200))
        XCTAssertTrue(ledger.advance(.reconfigured))
        _ = try pending(ledger.record(sourceFrameID: 3, encodedBytes: 30, encodedAt: 300))
        XCTAssertTrue(ledger.advance(.disconnected))

        XCTAssertEqual(ledger.record(sourceFrameID: 4, encodedBytes: 40, encodedAt: 400), .rejected)
        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertFalse(snapshot.active)
        XCTAssertEqual(snapshot.encoded, 3)
        XCTAssertEqual(snapshot.dropped, 3)
        XCTAssertEqual(snapshot.pending, 0)
        XCTAssertTrue(snapshot.isConserved)
        XCTAssertEqual(ledger.droppedCount(for: .sessionReset), 1)
        XCTAssertEqual(ledger.droppedCount(for: .reconfigured), 1)
        XCTAssertEqual(ledger.droppedCount(for: .disconnected), 1)
    }

    func testLateAccessUnitAfterDisconnectDoesNotPoisonNextSession() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver(maxPending: 4)
        _ = try pending(ledger.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        XCTAssertTrue(ledger.advance(.disconnected))

        // An in-flight VT callback may outlive platform teardown. It must fail closed without
        // preventing the following authenticated session from reactivating the same ledger owner.
        XCTAssertEqual(
            ledger.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200),
            .rejected
        )
        XCTAssertTrue(ledger.advance(.sessionReset))
        let current = try pending(
            ledger.record(sourceFrameID: 3, encodedBytes: 30, encodedAt: 300))
        XCTAssertEqual(ledger.settle(current, as: .reliableSubmitted), .recorded)

        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertEqual(snapshot.encoded, 2)
        XCTAssertEqual(snapshot.reliableSubmitted, 1)
        XCTAssertEqual(snapshot.dropped, 1)
        XCTAssertEqual(snapshot.pending, 0)
        XCTAssertTrue(snapshot.isConserved)
        XCTAssertEqual(ledger.droppedCount(for: .disconnected), 1)
    }

    func testCapacityAndIdentifierExhaustionFailClosedWithoutRouting() throws {
        try requirePortableCore()
        let capacity = HostMediaLedgerDriver(maxPending: 1)
        let first = try pending(capacity.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        XCTAssertEqual(
            capacity.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200),
            .dropped(.ledgerCapacity)
        )
        XCTAssertEqual(capacity.settle(first, as: .reliableSubmitted), .recorded)
        let capacitySnapshot = try XCTUnwrap(capacity.snapshot())
        XCTAssertEqual(capacitySnapshot.encoded, 2)
        XCTAssertEqual(capacitySnapshot.reliableSubmitted, 1)
        XCTAssertEqual(capacitySnapshot.dropped, 1)
        XCTAssertTrue(capacitySnapshot.isConserved)

        let exhausted = HostMediaLedgerDriver(maxPending: 2, firstToken: UInt64.max)
        let last = try pending(exhausted.record(sourceFrameID: 1, encodedBytes: 10, encodedAt: 100))
        XCTAssertEqual(
            exhausted.record(sourceFrameID: 2, encodedBytes: 20, encodedAt: 200),
            .dropped(.identifierExhausted)
        )
        XCTAssertEqual(exhausted.settle(last, as: .auxiliarySubmitted), .recorded)
        let exhaustedSnapshot = try XCTUnwrap(exhausted.snapshot())
        XCTAssertEqual(exhaustedSnapshot.encoded, 2)
        XCTAssertEqual(exhaustedSnapshot.auxiliarySubmitted, 1)
        XCTAssertEqual(exhaustedSnapshot.dropped, 1)
        XCTAssertTrue(exhaustedSnapshot.isConserved)
    }

    func testMalformedAccessUnitFactFailsClosedBeforeAnyRoute() throws {
        try requirePortableCore()
        let ledger = HostMediaLedgerDriver()
        XCTAssertEqual(
            ledger.record(sourceFrameID: 1, encodedBytes: 0, encodedAt: 1),
            .dropped(.invalidAccessUnit)
        )
        let snapshot = try XCTUnwrap(ledger.snapshot())
        XCTAssertEqual(snapshot.encoded, 1)
        XCTAssertEqual(snapshot.dropped, 1)
        XCTAssertTrue(snapshot.isConserved)
    }

    private func pending(_ allocation: HostMediaLedgerAllocation) throws -> PortableMediaTicket {
        guard case .pending(let ticket) = allocation else {
            XCTFail("expected pending allocation, got \(allocation)")
            throw TestError.notPending
        }
        return ticket
    }

    private func requirePortableCore() throws {
        guard PortableMediaLedgerRuntime.usesPortableCore else { throw XCTSkip("Rust core inactive") }
        XCTAssertTrue(PortableMediaLedgerRuntime.hasActiveABI)
    }

    private enum TestError: Error { case notPending }
}
