import Combine
import XCTest
@testable import superconnect_app_standard

private final class GraphLockedValue<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }
    func read() -> Value { lock.withLock { value } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&value) } }
}

@MainActor
final class DisplayGraphMutationCoordinatorTests: XCTestCase {
    func testDelayedCompletionKeepsMutationsFIFOAndPolicyRunsBeforeNextPublish() async {
        let graph = DisplayGraphMutationCoordinator()
        let participant = graph.makeParticipant { $0() }
        var published: [DisplayGraphMutationRequest] = []
        var trace: [String] = []
        var finishFirst: (() -> Void)?
        var finishSecond: (() -> Void)?
        let subscription = graph.publisher.sink {
            published.append($0)
            trace.append("publish-\($0.kind)")
        }

        participant.request(.create, operation: { done in
            trace.append("operate-create")
            finishFirst = done
        }, completion: { trace.append("participant-create") })
        participant.request(.destroy, operation: { done in
            trace.append("operate-destroy")
            finishSecond = done
        })

        await eventually { published.count == 1 }
        XCTAssertEqual(published[0].grant { drained in
            trace.append("policy-create-\(drained)")
        }, .granted)
        XCTAssertEqual(trace.last, "operate-create")
        XCTAssertEqual(published.count, 1, "second request must wait for real operation completion")

        finishFirst?()
        await eventually { published.count == 2 && trace.contains("participant-create") }
        XCTAssertLessThan(
            trace.firstIndex(of: "policy-create-false")!,
            trace.firstIndex(of: "publish-destroy")!
        )
        XCTAssertEqual(published[1].grant { drained in
            trace.append("policy-destroy-\(drained)")
        }, .granted)
        finishSecond?()
        await eventually { trace.contains("policy-destroy-true") }
        subscription.cancel()
    }

    func testClosingParticipantCancelsQueuedButRetainsActiveMutation() async {
        let graph = DisplayGraphMutationCoordinator()
        let active = graph.makeParticipant { $0() }
        let queued = graph.makeParticipant { $0() }
        var published: [DisplayGraphMutationRequest] = []
        var activeDone: (() -> Void)?
        var activeRan = false
        var queuedRan = false
        let subscription = graph.publisher.sink { published.append($0) }

        active.request(.create, operation: { done in
            activeRan = true
            activeDone = done
        })
        queued.requestSync(.destroy) { queuedRan = true }
        await eventually { published.count == 1 }
        active.close()
        queued.close()
        XCTAssertEqual(published[0].grant { _ in }, .granted)
        XCTAssertTrue(activeRan, "closing must not revoke an already active authority")
        activeDone?()
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(published.count, 1)
        XCTAssertFalse(queuedRan)
        subscription.cancel()
    }

    func testRetainedPrimaryTopologyFailClosesGrantInsideGraphLock() async {
        var retained = true
        let graph = DisplayGraphMutationCoordinator { retained }
        let participant = graph.makeParticipant { $0() }
        var request: DisplayGraphMutationRequest?
        var ran = false
        let subscription = graph.publisher.sink { request = $0 }
        participant.requestSync(.destroy) { ran = true }
        await eventually { request != nil }

        XCTAssertEqual(request!.grant { _ in }, .retainedTopology)
        XCTAssertFalse(ran)
        retained = false
        XCTAssertEqual(request!.grant { _ in }, .granted)
        await eventually { ran }
        subscription.cancel()
    }

    func testGraphEpochFencesPromotionAcrossEnqueueAndCompletion() async {
        let graph = DisplayGraphMutationCoordinator()
        let participant = graph.makeParticipant { $0() }
        let initialEpoch = graph.currentEpoch
        var request: DisplayGraphMutationRequest?
        var finish: (() -> Void)?
        let subscription = graph.publisher.sink { request = $0 }
        participant.request(.reconfigure, operation: { finish = $0 })
        await eventually { request != nil }
        XCTAssertFalse(graph.withQuiescentGraph(expectedEpoch: initialEpoch) {})
        XCTAssertEqual(request!.grant { _ in }, .granted)
        finish?()
        await eventually { !participant.hasPendingMutation }
        XCTAssertFalse(graph.withQuiescentGraph(expectedEpoch: initialEpoch) {})
        XCTAssertTrue(graph.withQuiescentGraph(expectedEpoch: graph.currentEpoch) {})
        subscription.cancel()
    }

    func testTokenAcquiredBetweenPrecheckAndGrantReturnsTypedRetainedRefusal() async {
        var retained = false
        let graph = DisplayGraphMutationCoordinator { retained }
        let participant = graph.makeParticipant { $0() }
        var request: DisplayGraphMutationRequest?
        var ran = false
        let subscription = graph.publisher.sink { request = $0 }
        participant.requestSync(.destroy) { ran = true }
        await eventually { request != nil }
        XCTAssertFalse(graph.hasRetainedTopologyAuthority)

        retained = true
        XCTAssertEqual(request!.grant { _ in }, .retainedTopology)
        XCTAssertFalse(ran)
        subscription.cancel()
    }

    func testClosedParticipantReportsDrainOnlyAfterItsActiveRequestFinishes() async {
        let graph = DisplayGraphMutationCoordinator()
        let participant = graph.makeParticipant { $0() }
        var request: DisplayGraphMutationRequest?
        var finish: (() -> Void)?
        var drainCount = 0
        let subscription = graph.publisher.sink { request = $0 }

        participant.request(.create) { finish = $0 }
        await eventually { request != nil }
        participant.close()
        participant.whenDrained { drainCount += 1 }
        XCTAssertEqual(request!.grant { _ in }, .granted)
        XCTAssertEqual(drainCount, 0, "an active stale create still owns graph authority")

        finish?()
        await eventually { drainCount == 1 }
        XCTAssertFalse(participant.hasPendingMutation)
        subscription.cancel()
    }

    func testResourceDrainNeverRunsGraphContinuationBeforeProducerActuallyStops() async {
        let releaseProducer = GraphLockedValue<(() -> Void)?>(nil)
        let afterStopCount = GraphLockedValue(0)
        let completionCount = GraphLockedValue(0)

        HostResourceDrain.perform(
            stop: { done in
                releaseProducer.mutate { $0 = done }
            },
            afterStop: {
                afterStopCount.mutate { $0 += 1 }
            },
            completionQueue: .main
        ) {
            completionCount.mutate { $0 += 1 }
        }

        await eventually { releaseProducer.read() != nil }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(afterStopCount.read(), 0)
        XCTAssertEqual(completionCount.read(), 0)

        releaseProducer.read()?()
        await eventually {
            afterStopCount.read() == 1 && completionCount.read() == 1
        }
    }

    func testTerminalRestoreFailureDrainsDetachedResourcesBeforePendingAndRetryDestroy() async {
        struct DetachedResources {
            let hasProducer: Bool
            let hasTransport: Bool
        }

        var producerStops = 0
        var transportStops = 0
        var destroyCount = 0
        var outcomes: [ConnectionDisconnectOutcome] = []
        var releaseProducer: (() -> Void)?

        HostTerminalTeardown.perform(
            resources: DetachedResources(hasProducer: true, hasTransport: true),
            restore: { false },
            drain: { resources, drained in
                XCTAssertTrue(resources.hasProducer)
                XCTAssertTrue(resources.hasTransport)
                producerStops += 1
                releaseProducer = {
                    transportStops += 1
                    drained()
                }
            },
            destroy: { done in
                destroyCount += 1
                done(true)
            },
            completion: { outcomes.append($0) }
        )

        XCTAssertEqual(producerStops, 1)
        XCTAssertEqual(transportStops, 0)
        XCTAssertEqual(destroyCount, 0, "failed restore must retain the virtual display")
        XCTAssertTrue(outcomes.isEmpty, "restorePending is not terminal until resources drain")

        releaseProducer?()
        await eventually { outcomes == [.restorePending] }
        XCTAssertEqual(transportStops, 1)
        XCTAssertEqual(destroyCount, 0)

        HostTerminalTeardown.perform(
            resources: DetachedResources(hasProducer: false, hasTransport: false),
            restore: { true },
            drain: { resources, drained in
                XCTAssertFalse(resources.hasProducer)
                XCTAssertFalse(resources.hasTransport)
                drained()
            },
            destroy: { done in
                destroyCount += 1
                done(true)
            },
            completion: { outcomes.append($0) }
        )

        XCTAssertEqual(producerStops, 1, "retry must not stop the detached producer twice")
        XCTAssertEqual(transportStops, 1, "retry must not stop the detached transport twice")
        XCTAssertEqual(destroyCount, 1)
        XCTAssertEqual(outcomes, [.restorePending, .complete])
    }

    func testPerEngineDrainBarrierSerializesTwoOverlappingReconfigures() async {
        let barrier = HostResourceDrainBarrier()
        let releaseFirst = GraphLockedValue<(() -> Void)?>(nil)
        let trace = GraphLockedValue([String]())

        barrier.enqueue(dispatch: { $0() }) { done in
            trace.mutate { $0.append("first-start") }
            releaseFirst.mutate { $0 = done }
        }
        barrier.enqueue(dispatch: { $0() }) { done in
            trace.mutate { $0.append("second-start") }
            done()
        }

        await eventually { releaseFirst.read() != nil }
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(trace.read(), ["first-start"])
        releaseFirst.read()?()
        await eventually { trace.read() == ["first-start", "second-start"] }
    }

    private func eventually(
        timeout: TimeInterval = 1,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(predicate())
    }
}
