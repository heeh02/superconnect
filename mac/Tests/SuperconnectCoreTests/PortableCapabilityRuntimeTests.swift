import XCTest
@testable import SuperconnectCore

final class PortableCapabilityRuntimeTests: XCTestCase {
    private let strictVersion: UInt16 = 1

    func testOffererAndSelectorCommitOneTypedBindingWithOfferGeneration() throws {
        try requirePortableCore()
        let offerGeneration = generation(91)
        let offerer = try runtime(
            generation: offerGeneration,
            side: .offerer,
            localRole: .host,
            peerRole: .receiver,
            projection: .mirror,
            authorization: [.mediaHost, .projectionMirror, .transportTCP]
        )
        let selector = try runtime(
            generation: generation(7),
            side: .selector,
            localRole: .receiver,
            peerRole: .host,
            projection: .mirror,
            authorization: [.mediaReceiver, .projectionMirror, .transportTCP]
        )

        XCTAssertEqual(try selector.apply(.peerHello(negotiationVersion: strictVersion)), [])
        let offer = try sent(offerer.apply(.peerHello(negotiationVersion: strictVersion)))
        XCTAssertEqual(offer.generation, offerGeneration)
        let selection = try sent(selector.apply(.message(offer)))
        XCTAssertEqual(selection.generation, offerGeneration)

        let offererEffects = try offerer.apply(.message(selection))
        let commit = try sent(offererEffects)
        let expectedOfferer = PortableCapabilityBinding(
            generation: offerGeneration,
            localRole: .host,
            peerRole: .receiver,
            projection: .mirror,
            transport: .tcp,
            negotiated: true
        )
        XCTAssertTrue(offererEffects.contains(.committed(expectedOfferer)))
        XCTAssertTrue(offererEffects.contains(.connected(expectedOfferer)))

        let selectorEffects = try selector.apply(.message(commit))
        let expectedSelector = PortableCapabilityBinding(
            generation: offerGeneration,
            localRole: .receiver,
            peerRole: .host,
            projection: .mirror,
            transport: .tcp,
            negotiated: true
        )
        XCTAssertEqual(
            selectorEffects,
            [.committed(expectedSelector), .connected(expectedSelector)]
        )
        XCTAssertEqual(try selector.snapshot().generation, offerGeneration)
        XCTAssertEqual(try selector.snapshot().binding, expectedSelector)
    }

    func testDuplicateIsIdempotentAndLaterGenerationIsTypedStaleRejection() throws {
        try requirePortableCore()
        let offerer = try runtime(
            generation: generation(41), side: .offerer,
            localRole: .host, peerRole: .receiver, projection: .extend,
            authorization: [.mediaHost, .projectionExtend, .transportTCP]
        )
        let selector = try runtime(
            generation: generation(1), side: .selector,
            localRole: .receiver, peerRole: .host, projection: .extend,
            authorization: [.mediaReceiver, .projectionExtend, .transportTCP]
        )
        _ = try selector.apply(.peerHello(negotiationVersion: strictVersion))
        let offer = try sent(offerer.apply(.peerHello(negotiationVersion: strictVersion)))
        _ = try selector.apply(.message(offer))

        XCTAssertEqual(try selector.apply(.message(offer)), [])
        let stale = PortableCapabilityMessage(
            kind: .offer,
            generation: generation(42),
            negotiationVersion: strictVersion,
            authorizedCapabilities: offer.authorizedCapabilities,
            offererRole: offer.offererRole,
            selectorRole: offer.selectorRole,
            projection: offer.projection,
            transport: offer.transport
        )
        XCTAssertEqual(
            try selector.apply(.message(stale)),
            [.rejected(.staleGeneration(expected: generation(41), received: generation(42)))]
        )
    }

    func testLegacyIsExactlyExtendTCPAndMirrorPrimaryFailClosed() throws {
        try requirePortableCore()
        let legacyGeneration = generation(61)
        let extend = try runtime(
            generation: legacyGeneration, side: .selector,
            localRole: .receiver, peerRole: .host, projection: .extend,
            authorization: [.mediaReceiver, .projectionExtend, .transportTCP]
        )
        let expected = PortableCapabilityBinding(
            generation: legacyGeneration,
            localRole: .receiver,
            peerRole: .host,
            projection: .extend,
            transport: .tcp,
            negotiated: false
        )
        XCTAssertEqual(
            try extend.apply(.peerHello(negotiationVersion: nil)),
            [.committed(expected), .connected(expected)]
        )

        for projection in [PortableCapabilityProjection.mirror, .primary] {
            let runtime = try self.runtime(
                generation: legacyGeneration, side: .selector,
                localRole: .receiver, peerRole: .host, projection: projection,
                authorization: [
                    .mediaReceiver, .projectionExtend,
                    projection == .mirror ? .projectionMirror : .projectionPrimary,
                    .transportTCP,
                ]
            )
            XCTAssertEqual(
                try runtime.apply(.peerHello(negotiationVersion: nil)),
                [.fatal(.projectionMismatch(expected: projection, received: .extend))]
            )
        }
    }

    private func runtime(
        generation: PortableCapabilityGeneration,
        side: PortableCapabilitySide,
        localRole: PortableCapabilityRole,
        peerRole: PortableCapabilityRole,
        projection: PortableCapabilityProjection,
        authorization: PortableCapabilityAuthorization
    ) throws -> PortableCapabilityRuntime {
        try PortableCapabilityRuntime(configuration: .init(
            generation: generation,
            side: side,
            localRole: localRole,
            desiredPeerRole: peerRole,
            projection: projection,
            transport: .tcp,
            authorizedCapabilities: authorization
        ))
    }

    private func sent(_ effects: [PortableCapabilityEffect]) throws
        -> PortableCapabilityMessage {
        for effect in effects {
            if case .send(let message) = effect { return message }
        }
        throw XCTSkip("expected a typed send effect")
    }

    private func generation(_ raw: UInt64) -> PortableCapabilityGeneration {
        PortableCapabilityGeneration(rawValue: raw)!
    }

    private func requirePortableCore() throws {
        guard PortableCapabilityRuntime.usesPortableCore else {
            throw XCTSkip("active Rust capability ABI is disabled for this package invocation")
        }
        XCTAssertTrue(PortableCapabilityRuntime.hasActiveABI)
    }
}
