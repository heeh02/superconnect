import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderHandshakeTimerDriverTests: XCTestCase {
    func testFireIsOneShotAndDuplicateArmCannotReplaceOwnerTimer() {
        let factory = ManualHandshakeTimerSourceFactory()
        let driver = makeDriver(factory: factory)
        let first = timerContext(generation: 7, token: 11)
        let duplicate = timerContext(generation: 7, token: 12)
        var fired = [MacPrivateResponderTimerContext]()

        driver.arm(context: first) { fired.append($0) }
        driver.arm(context: duplicate) { fired.append($0) }
        XCTAssertEqual(factory.sources.count, 1)

        factory.sources[0].fireInstalledHandler(at: 0)
        factory.sources[0].fireInstalledHandler(at: 0)

        XCTAssertEqual(fired, [first])
        XCTAssertEqual(factory.sources[0].cancelCount, 1)
    }

    func testExactCancelSuppressesLateFireAndAllowsRearm() {
        let factory = ManualHandshakeTimerSourceFactory()
        let driver = makeDriver(factory: factory)
        let first = timerContext(generation: 7, token: 21)
        let second = timerContext(generation: 7, token: 22)
        var fired = [MacPrivateResponderTimerContext]()

        driver.arm(context: first) { fired.append($0) }
        driver.cancel(context: timerContext(generation: 7, token: 99))
        driver.cancel(context: timerContext(generation: 8, token: 21))
        XCTAssertEqual(factory.sources[0].cancelCount, 0)

        driver.cancel(context: first)
        XCTAssertEqual(factory.sources[0].cancelCount, 1)
        driver.arm(context: second) { fired.append($0) }
        XCTAssertEqual(factory.sources.count, 2)

        factory.sources[0].fireInstalledHandler(at: 0)
        factory.sources[1].fireInstalledHandler(at: 0)
        factory.sources[1].fireInstalledHandler(at: 0)

        XCTAssertEqual(fired, [second])
        XCTAssertEqual(factory.sources[1].cancelCount, 1)
    }

    func testMismatchedGenerationCannotArmAndDeinitCancelsBoundedTimer() {
        let factory = ManualHandshakeTimerSourceFactory()
        var driver: MacPrivateResponderHandshakeTimerDriver? = makeDriver(factory: factory)
        driver?.arm(context: timerContext(generation: 8, token: 31)) { _ in
            XCTFail("a stale generation must never fire")
        }
        XCTAssertTrue(factory.sources.isEmpty)

        driver?.arm(context: timerContext(generation: 7, token: 32)) { _ in
            XCTFail("deinit must cancel the active timer")
        }
        XCTAssertEqual(factory.sources.count, 1)
        driver = nil

        XCTAssertEqual(factory.sources[0].cancelCount, 1)
        factory.sources[0].fireInstalledHandler(at: 0)
    }

    private func makeDriver(
        factory: ManualHandshakeTimerSourceFactory
    ) -> MacPrivateResponderHandshakeTimerDriver {
        MacPrivateResponderHandshakeTimerDriver(
            context: wireContext(),
            timeout: .seconds(30),
            executor: DispatchQueue(label: "timer-driver-tests"),
            sourceFactory: factory.makeSource(queue:)
        )
    }
}

final class MacPrivateResponderEnrollmentApprovalDriverTests: XCTestCase {
    func testAcceptAndRejectPreserveTypedRequestAndOperationContext() throws {
        let accept = ApprovalHarness()
        let accepting = makeApprovalDriver(harness: accept)
        let acceptedContext = operationContext(generation: 7, operation: 41)
        let key = Data([4, 1, 2, 3])
        var accepted = [MacPrivateResponderOperationCompletion<Bool>]()

        accepting.requestApproval(
            context: acceptedContext,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: key
        ) { accepted.append($0) }
        accepting.waitUntilIdleForTesting()
        let request = try XCTUnwrap(accept.requests.first)
        XCTAssertEqual(request.ownerContext, wireContext())
        XCTAssertEqual(request.operationContext, acceptedContext)
        XCTAssertEqual(request.peer, try PortableSessionIdentity("tablet-peer"))
        XCTAssertEqual(request.peerEnrollmentPublicKey, key)
        accept.completions[0](.success(true))
        accepting.waitUntilIdleForTesting()
        XCTAssertEqual(accepted.count, 1)
        XCTAssertEqual(accepted[0].context, acceptedContext)
        XCTAssertEqual(try accepted[0].result.get(), true)

        let reject = ApprovalHarness()
        let rejecting = makeApprovalDriver(harness: reject)
        let rejectedContext = operationContext(generation: 7, operation: 42)
        var rejected = [MacPrivateResponderOperationCompletion<Bool>]()
        rejecting.requestApproval(
            context: rejectedContext,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: key
        ) { rejected.append($0) }
        rejecting.waitUntilIdleForTesting()
        reject.completions[0](.success(false))
        rejecting.waitUntilIdleForTesting()
        XCTAssertEqual(rejected.count, 1)
        XCTAssertEqual(rejected[0].context, rejectedContext)
        XCTAssertEqual(try rejected[0].result.get(), false)
    }

    func testDuplicateApprovalCompletionIsForwardedExactlyOnce() throws {
        let harness = ApprovalHarness()
        let driver = makeApprovalDriver(harness: harness)
        let context = operationContext(generation: 7, operation: 51)
        var completions = [MacPrivateResponderOperationCompletion<Bool>]()
        driver.requestApproval(
            context: context,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: Data([4, 5])
        ) { completions.append($0) }
        driver.waitUntilIdleForTesting()

        harness.completions[0](.success(true))
        harness.completions[0](.success(false))
        driver.waitUntilIdleForTesting()

        XCTAssertEqual(completions.count, 1)
        XCTAssertEqual(completions[0].context, context)
        XCTAssertEqual(try completions[0].result.get(), true)
    }

    func testExactCancelDropsLateCompletionAndOldTicketCannotCompleteReusedOperation() throws {
        let harness = ApprovalHarness()
        let driver = makeApprovalDriver(harness: harness)
        let context = operationContext(generation: 7, operation: 61)
        let wrong = operationContext(generation: 7, operation: 62)
        var completions = [MacPrivateResponderOperationCompletion<Bool>]()
        driver.requestApproval(
            context: context,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: Data([4, 6])
        ) { completions.append($0) }
        driver.waitUntilIdleForTesting()
        driver.cancel(context: wrong)
        harness.completions[0](.success(true))
        driver.waitUntilIdleForTesting()
        XCTAssertEqual(completions.count, 1)

        driver.requestApproval(
            context: context,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: Data([4, 7])
        ) { completions.append($0) }
        driver.waitUntilIdleForTesting()
        driver.cancel(context: context)
        harness.completions[1](.success(true))
        driver.waitUntilIdleForTesting()
        XCTAssertEqual(completions.count, 1)

        driver.requestApproval(
            context: context,
            peer: "tablet-peer",
            peerEnrollmentPublicKey: Data([4, 8])
        ) { completions.append($0) }
        driver.waitUntilIdleForTesting()
        harness.completions[1](.success(false))
        harness.completions[2](.success(false))
        driver.waitUntilIdleForTesting()

        XCTAssertEqual(completions.count, 2)
        XCTAssertEqual(try completions[1].result.get(), false)
    }

    func testStaleGenerationAndInvalidPeerFailClosedWithoutCallingApproval() {
        let harness = ApprovalHarness()
        let driver = makeApprovalDriver(harness: harness)
        let contexts = [
            operationContext(generation: 8, operation: 71),
            operationContext(generation: 7, operation: 72),
        ]
        var completions = [MacPrivateResponderOperationCompletion<Bool>]()
        driver.requestApproval(
            context: contexts[0], peer: "tablet-peer", peerEnrollmentPublicKey: Data([4])
        ) { completions.append($0) }
        driver.requestApproval(
            context: contexts[1], peer: "bad|peer", peerEnrollmentPublicKey: Data([4])
        ) { completions.append($0) }
        driver.waitUntilIdleForTesting()

        XCTAssertTrue(harness.requests.isEmpty)
        XCTAssertEqual(completions.map(\.context), contexts)
        for completion in completions {
            XCTAssertThrowsError(try completion.result.get())
        }
    }

    private func makeApprovalDriver(
        harness: ApprovalHarness
    ) -> MacPrivateResponderEnrollmentApprovalDriver {
        MacPrivateResponderEnrollmentApprovalDriver(
            context: wireContext(),
            executor: DispatchQueue(label: "approval-driver-tests"),
            approval: harness.approve(request:completion:)
        )
    }
}

private final class ManualHandshakeTimerSourceFactory {
    var sources = [ManualHandshakeTimerSource]()

    func makeSource(queue: DispatchQueue) -> any MacPrivateResponderHandshakeTimerSource {
        let source = ManualHandshakeTimerSource()
        sources.append(source)
        return source
    }
}

private final class ManualHandshakeTimerSource: MacPrivateResponderHandshakeTimerSource {
    var installedHandlers = [() -> Void]()
    var scheduleCount = 0
    var activateCount = 0
    var cancelCount = 0

    func schedule(after: DispatchTimeInterval) { scheduleCount += 1 }
    func setEventHandler(_ handler: @escaping () -> Void) { installedHandlers.append(handler) }
    func activate() { activateCount += 1 }
    func cancel() { cancelCount += 1 }

    func fireInstalledHandler(at index: Int) {
        installedHandlers[index]()
    }
}

private final class ApprovalHarness {
    var requests = [MacPrivateResponderEnrollmentApprovalRequest]()
    var completions = [(Result<Bool, MacPrivateResponderPlatformError>) -> Void]()

    func approve(
        request: MacPrivateResponderEnrollmentApprovalRequest,
        completion: @escaping (Result<Bool, MacPrivateResponderPlatformError>) -> Void
    ) {
        requests.append(request)
        completions.append(completion)
    }
}

private func wireContext() -> MacPrivateSessionControlWireContext {
    .init(
        owner: MacReceiverTransportOwnerID(rawValue: 3)!,
        wireGeneration: MacReceiverWireGeneration(rawValue: 5)!,
        sessionGeneration: PortableSessionGeneration(rawValue: 7)!
    )
}

private func timerContext(
    generation: UInt64,
    token: UInt64
) -> MacPrivateResponderTimerContext {
    .init(
        generation: PortableSessionGeneration(rawValue: generation)!,
        token: PortableSessionTimerToken(rawValue: token)!
    )
}

private func operationContext(
    generation: UInt64,
    operation: UInt64
) -> MacPrivateResponderOperationContext {
    .init(
        generation: PortableSessionGeneration(rawValue: generation)!,
        operation: PortableSessionOperationID(rawValue: operation)!
    )
}
