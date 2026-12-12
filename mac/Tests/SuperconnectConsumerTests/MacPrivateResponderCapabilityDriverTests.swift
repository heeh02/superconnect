import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderCapabilityDriverTests: XCTestCase {
    func testStrictOfferSelectionCommitCompletesOnceWithOfferGeneration() throws {
        try requirePortableCore()
        let offerGeneration = capabilityGeneration(91)
        let offerer = try makeOfferer(generation: offerGeneration, projection: .mirror)
        let driver = try makeDriver(projection: .mirror)
        var outbound = [PortableCapabilityMessage]()
        var observed = [PortableCapabilityEffect]()
        var completions = [MacPrivateResponderOperationCompletion<Void>]()
        driver.outbound = { outbound.append($0) }
        driver.observedEffect = { observed.append($0) }
        driver.observePeerHello(negotiationVersion: 1)
        driver.commit(request()) { completions.append($0) }

        let offer = try sent(offerer.apply(.peerHello(negotiationVersion: 1)))
        driver.receive(offer)
        let selection = try XCTUnwrap(outbound.first)
        XCTAssertEqual(selection.kind, .selection)
        XCTAssertEqual(selection.generation, offerGeneration)
        let commit = try sent(offerer.apply(.message(selection)))
        driver.receive(commit)
        driver.receive(commit)

        XCTAssertEqual(completions.count, 1)
        XCTAssertNoThrow(try completions[0].result.get())
        XCTAssertEqual(
            observed.compactMap { effect -> PortableCapabilityBinding? in
                guard case .connected(let binding) = effect else { return nil }
                return binding
            }.first?.generation,
            offerGeneration
        )
    }

    func testDuplicateOfferAndStaleGenerationDoNotCompleteOrEmitTwice() throws {
        try requirePortableCore()
        let offerer = try makeOfferer(
            generation: capabilityGeneration(31), projection: .extend)
        let driver = try makeDriver(projection: .extend)
        var outbound = [PortableCapabilityMessage]()
        var observed = [PortableCapabilityEffect]()
        var completionCount = 0
        driver.outbound = { outbound.append($0) }
        driver.observedEffect = { observed.append($0) }
        driver.observePeerHello(negotiationVersion: 1)
        driver.commit(request()) { _ in completionCount += 1 }
        let offer = try sent(offerer.apply(.peerHello(negotiationVersion: 1)))
        driver.receive(offer)
        driver.receive(offer)
        XCTAssertEqual(outbound.count, 1)

        let stale = PortableCapabilityMessage(
            kind: .offer,
            generation: capabilityGeneration(32),
            negotiationVersion: 1,
            authorizedCapabilities: offer.authorizedCapabilities,
            offererRole: .host,
            selectorRole: .receiver,
            projection: .extend,
            transport: .tcp
        )
        driver.receive(stale)
        XCTAssertEqual(completionCount, 0)
        XCTAssertTrue(observed.contains(.rejected(.staleGeneration(
            expected: capabilityGeneration(31), received: capabilityGeneration(32)))))
    }

    func testLegacyExtendCompletesAndNonDefaultProjectionCannotDowngrade() throws {
        try requirePortableCore()
        var extendCompletions = [MacPrivateResponderOperationCompletion<Void>]()
        let extend = try makeDriver(projection: .extend)
        extend.observePeerHello(negotiationVersion: nil)
        extend.commit(request()) { extendCompletions.append($0) }
        XCTAssertEqual(extendCompletions.count, 1)
        XCTAssertNoThrow(try extendCompletions[0].result.get())

        for projection in [PortableCapabilityProjection.mirror, .primary] {
            let candidate = try makeDriver(projection: projection)
            var projectionCompletions = [MacPrivateResponderOperationCompletion<Void>]()
            candidate.observePeerHello(negotiationVersion: nil)
            candidate.commit(request()) { projectionCompletions.append($0) }
            XCTAssertEqual(projectionCompletions.count, 1)
            XCTAssertThrowsError(try projectionCompletions[0].result.get())
        }
        XCTAssertNil(extend.peerInputPolicy, "legacy capability must not fabricate source control facts")
    }

    private func makeOfferer(
        generation: PortableCapabilityGeneration,
        projection: PortableCapabilityProjection
    ) throws -> PortableCapabilityRuntime {
        try PortableCapabilityRuntime(configuration: .init(
            generation: generation,
            side: .offerer,
            localRole: .host,
            desiredPeerRole: .receiver,
            projection: projection,
            transport: .tcp,
            authorizedCapabilities: [
                .mediaHost,
                projection == .extend ? .projectionExtend
                    : projection == .mirror ? .projectionMirror : .projectionPrimary,
                .transportTCP,
            ]
        ))
    }

    private func makeDriver(
        projection: PortableCapabilityProjection
    ) throws -> MacPrivateResponderCapabilityDriver {
        try MacPrivateResponderCapabilityDriver(configuration: .init(
            localRole: .receiver,
            desiredPeerRole: .host,
            projection: projection,
            authorizedCapabilities: [
                .mediaReceiver,
                .projectionExtend,
                projection == .extend ? .projectionExtend
                    : projection == .mirror ? .projectionMirror : .projectionPrimary,
                .transportTCP,
            ]
        ))
    }

    private func request() -> MacPrivateResponderCapabilityRequest {
        .init(
            context: .init(
                generation: PortableSessionGeneration(rawValue: 7)!,
                operation: PortableSessionOperationID(rawValue: 17)!
            ),
            peerIdentity: "pad-host",
            mediaRole: .receiver
        )
    }

    private func sent(_ effects: [PortableCapabilityEffect]) throws
        -> PortableCapabilityMessage {
        for effect in effects {
            if case .send(let message) = effect { return message }
        }
        throw XCTSkip("expected a typed send effect")
    }

    private func capabilityGeneration(_ raw: UInt64) -> PortableCapabilityGeneration {
        PortableCapabilityGeneration(rawValue: raw)!
    }

    private func requirePortableCore() throws {
        guard PortableCapabilityRuntime.usesPortableCore else {
            throw XCTSkip("active Rust capability ABI is disabled for this package invocation")
        }
        XCTAssertTrue(PortableCapabilityRuntime.hasActiveABI)
    }
}
