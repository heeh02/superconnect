import XCTest
@testable import SuperconnectCore
import SuperconnectCoreFFI

final class PortableCapabilityIntentRuntimeTests: XCTestCase {
    private let generation: UInt64 = 91
    // Automatic is a request-time draft value; the advertised profile contains only concrete
    // transport implementations so the reducer must select one before emitting effects.
    private let concreteCapabilities: UInt64 =
        0x7 | 0x0f00 | 0x0007_0000 | 0x0700_0000
        | 0x0000_0003_0000_0000 | 0x0000_0700_0000_0000

    private var sourceIntent: PortableCapabilityIntentResolved {
        PortableCapabilityIntentResolved(
            localRole: .source,
            sourceTopology: .application,
            sinkPresentation: .fullscreen,
            inputPolicy: .requestControl,
            transportPreference: .automatic,
            topology: .localMultiPeer
        )
    }

    private var sinkIntent: PortableCapabilityIntentResolved {
        PortableCapabilityIntentResolved(
            localRole: .sink,
            sourceTopology: .application,
            sinkPresentation: .fullscreen,
            inputPolicy: .requestControl,
            transportPreference: .automatic,
            topology: .localMultiPeer
        )
    }

    private var sourceExpectedIntent: PortableCapabilityIntentResolved {
        PortableCapabilityIntentResolved(
            localRole: .source,
            sourceTopology: .application,
            sinkPresentation: .fullscreen,
            inputPolicy: .requestControl,
            transportPreference: .lowestLatency,
            topology: .localMultiPeer
        )
    }

    private var sinkExpectedIntent: PortableCapabilityIntentResolved {
        PortableCapabilityIntentResolved(
            localRole: .sink,
            sourceTopology: .application,
            sinkPresentation: .fullscreen,
            inputPolicy: .requestControl,
            transportPreference: .lowestLatency,
            topology: .localMultiPeer
        )
    }

    private func negotiation(
        side: PortableCapabilityIntentSide,
        localIntent: PortableCapabilityIntentResolved,
        peerRole: PortableCapabilityIntentRole
    ) throws -> PortableCapabilityIntentNegotiation {
        try PortableCapabilityIntentNegotiation(config: .init(
            generation: generation,
            productCapabilities: concreteCapabilities,
            peerCapabilities: concreteCapabilities,
            side: side,
            desiredPeerRole: peerRole,
            intent: localIntent
        ))
    }

    func testSixAxisHandshakePreservesMessagesEffectsAndSnapshots() throws {
        let offerer = try negotiation(side: .offerer, localIntent: sourceIntent, peerRole: .sink)
        let selector = try negotiation(side: .selector, localIntent: sinkIntent, peerRole: .source)
        var effectSignature = [UInt8]()

        XCTAssertEqual(try selector.apply(.peerHello(
            generation: generation,
            negotiationVersion: 2
        )), [])
        let offerEffects = try offerer.apply(.peerHello(
            generation: generation,
            negotiationVersion: 2
        ))
        effectSignature += offerEffects.map(Self.effectType)
        guard offerEffects.count == 1,
              case let .send(offer) = offerEffects[0] else {
            return XCTFail("unexpected offer effects: \(offerEffects)")
        }
        XCTAssertEqual(offer.kind, .offer)
        XCTAssertEqual(offer.resolvedIntent, sourceExpectedIntent)
        XCTAssertEqual(offer.projection, sourceExpectedIntent.sourceTopology)
        XCTAssertEqual(offer.transport, sourceExpectedIntent.transportPreference)

        let selectionEffects = try selector.apply(.message(offer))
        effectSignature += selectionEffects.map(Self.effectType)
        guard selectionEffects.count == 1,
              case let .send(selection) = selectionEffects[0] else {
            return XCTFail("unexpected selection effects: \(selectionEffects)")
        }
        XCTAssertEqual(selection.kind, .selection)
        XCTAssertEqual(selection.resolvedIntent, sinkExpectedIntent)

        let terminal = try offerer.apply(.message(selection))
        effectSignature += terminal.map(Self.effectType)
        guard terminal.count == 3,
              case let .send(commit) = terminal[0],
              case let .committed(sourceBinding) = terminal[1],
              case let .connected(connected) = terminal[2] else {
            return XCTFail("unexpected offerer terminal effects: \(terminal)")
        }
        XCTAssertEqual(commit.kind, .commit)
        XCTAssertEqual(sourceBinding, connected)
        XCTAssertEqual(sourceBinding.localIntent, sourceExpectedIntent)
        XCTAssertEqual(sourceBinding.peerRole, .sink)
        XCTAssertTrue(sourceBinding.negotiated)

        let selectorTerminal = try selector.apply(.message(commit))
        effectSignature += selectorTerminal.map(Self.effectType)
        XCTAssertEqual(
            selectorTerminal,
            [
                .committed(.init(localIntent: sinkExpectedIntent, peerRole: .source, negotiated: true)),
                .connected(.init(localIntent: sinkExpectedIntent, peerRole: .source, negotiated: true)),
            ]
        )
        XCTAssertEqual(try offerer.snapshot().binding, sourceBinding)
        XCTAssertEqual(try selector.snapshot().binding?.localIntent, sinkExpectedIntent)
        XCTAssertEqual(try offerer.snapshot().resolvedIntent, sourceExpectedIntent)
        XCTAssertEqual(try selector.snapshot().resolvedIntent, sinkExpectedIntent)
        XCTAssertEqual(effectSignature, [1, 2, 3, 4, 5, 4, 5])
    }

    func testRejectedAndFatalDetailsAreDecodedWithoutExecutingEffects() throws {
        let offerer = try negotiation(side: .offerer, localIntent: sourceIntent, peerRole: .sink)
        XCTAssertEqual(
            try offerer.apply(.peerHello(generation: generation - 1, negotiationVersion: 2)),
            [.rejected(.staleGeneration(expected: generation, received: generation - 1))]
        )
        let offerEffects = try offerer.apply(.peerHello(
            generation: generation,
            negotiationVersion: 2
        ))
        guard offerEffects.count == 1,
              case let .send(offer) = offerEffects[0] else {
            return XCTFail("offer was not emitted")
        }

        let mismatchedSelection = PortableCapabilityIntentMessage(
            kind: .selection,
            generation: offer.generation,
            negotiationVersion: offer.negotiationVersion,
            offererRole: .source,
            selectorRole: .sink,
            projection: .mirror,
            transport: .automatic,
            resolvedIntent: sinkIntent
        )
        XCTAssertEqual(
            try offerer.apply(.message(mismatchedSelection)),
            [.fatal(.projectionMismatch(expected: .application, received: .mirror))]
        )
        XCTAssertNil(try offerer.snapshot().binding)
    }

    func testInvalidConfigurationFailsClosedAtTheFFIBoundary() {
        XCTAssertThrowsError(try PortableCapabilityIntentNegotiation(config: .init(
            generation: 0,
            productCapabilities: concreteCapabilities,
            peerCapabilities: concreteCapabilities,
            side: .offerer,
            desiredPeerRole: .sink,
            intent: sourceIntent
        ))) { error in
            XCTAssertEqual(error as? PortableCapabilityIntentError, .ffiStatus(1))
        }
    }

    func testEventEncoderProjectsEveryFieldWithoutChangingWireState() {
        let message = PortableCapabilityIntentMessage(
            kind: .offer,
            generation: generation,
            negotiationVersion: 2,
            offererRole: .source,
            selectorRole: .sink,
            projection: .application,
            transport: .automatic,
            resolvedIntent: sourceIntent
        )
        let value = PortableCapabilityIntentFFICodec.encodeEvent(.message(message))
        XCTAssertEqual(value.struct_size, 40)
        XCTAssertEqual(value.api_version, 2)
        XCTAssertEqual(value.generation, generation)
        XCTAssertEqual(value.negotiation_version, 2)
        XCTAssertEqual(value.event_type, 2)
        XCTAssertEqual(value.has_negotiation_version, 1)
        XCTAssertEqual(value.offerer_role, 1)
        XCTAssertEqual(value.selector_role, 2)
        XCTAssertEqual(value.projection, 4)
        XCTAssertEqual(value.transport, 3)
        XCTAssertEqual(value.local_role, 1)
        XCTAssertEqual(value.source_topology, 4)
        XCTAssertEqual(value.sink_presentation, 2)
        XCTAssertEqual(value.input_policy, 3)
        XCTAssertEqual(value.transport_preference, 3)
        XCTAssertEqual(value.topology, 2)
        XCTAssertEqual(value.reserved1, 0)
    }

    func testV1ResolutionAndV2SnapshotHaveExactSixAxisParity() throws {
        var product = ScCollaborationIntentProfileV1()
        product.struct_size = UInt32(MemoryLayout<ScCollaborationIntentProfileV1>.size)
        product.api_version = 1
        product.capabilities = concreteCapabilities
        var peer = product
        var draft = ScCollaborationIntentDraftV1()
        draft.struct_size = UInt32(MemoryLayout<ScCollaborationIntentDraftV1>.size)
        draft.api_version = 1
        draft.local_role = 1
        draft.source_topology = 4
        draft.sink_presentation = 2
        draft.input_policy = 3
        draft.transport_preference = 3
        draft.topology = 2
        var resolved = ScCollaborationIntentResolvedV1()
        resolved.struct_size = UInt32(MemoryLayout<ScCollaborationIntentResolvedV1>.size)
        resolved.api_version = 1
        var error = ScCollaborationIntentErrorV1()
        error.struct_size = UInt32(MemoryLayout<ScCollaborationIntentErrorV1>.size)
        error.api_version = 1
        XCTAssertEqual(sc_collaboration_intent_resolve_v1(
            &product, &peer, &draft, &resolved, &error
        ), Int32(SC_OK))

        let v2 = try negotiation(side: .offerer, localIntent: sourceIntent, peerRole: .sink)
        let snapshot = try v2.snapshot()
        XCTAssertEqual(resolved.local_role, snapshot.resolvedIntent.localRole.rawValue)
        XCTAssertEqual(
            resolved.source_topology,
            snapshot.resolvedIntent.sourceTopology.rawValue
        )
        XCTAssertEqual(
            resolved.sink_presentation,
            snapshot.resolvedIntent.sinkPresentation.rawValue
        )
        XCTAssertEqual(resolved.input_policy, snapshot.resolvedIntent.inputPolicy.rawValue)
        XCTAssertEqual(
            resolved.transport_preference,
            snapshot.resolvedIntent.transportPreference.rawValue
        )
        XCTAssertEqual(resolved.topology, snapshot.resolvedIntent.topology.rawValue)
        XCTAssertNil(snapshot.binding)
    }

    func testEffectDecoderRejectsNonzeroUnusedFields() throws {
        var value = ScCapabilityIntentEffectV2()
        value.struct_size = UInt32(MemoryLayout<ScCapabilityIntentEffectV2>.size)
        value.api_version = 2
        value.generation = generation
        value.negotiation_version = 2
        value.effect_type = 1
        value.offerer_role = 1
        value.selector_role = 2
        value.projection = 4
        value.transport = 3
        value.resolved_local_role = 1
        value.resolved_source_topology = 4
        value.resolved_sink_presentation = 2
        value.resolved_input_policy = 3
        value.resolved_transport_preference = 3
        value.resolved_topology = 2
        XCTAssertEqual(
            try PortableCapabilityIntentFFICodec.decodeEffect(value),
            .send(.init(
                kind: .offer,
                generation: generation,
                negotiationVersion: 2,
                offererRole: .source,
                selectorRole: .sink,
                projection: .application,
                transport: .automatic,
                resolvedIntent: sourceIntent
            ))
        )

        value.local_role = 1
        XCTAssertThrowsError(try PortableCapabilityIntentFFICodec.decodeEffect(value)) { error in
            XCTAssertEqual(error as? PortableCapabilityIntentError, .ffiStatus(Int32(SC_INTERNAL_ERROR)))
        }
    }

    private static func effectType(_ effect: PortableCapabilityIntentEffect) -> UInt8 {
        switch effect {
        case let .send(message): return message.kind.rawValue
        case .committed: return 4
        case .connected: return 5
        case .rejected: return 6
        case .fatal: return 7
        }
    }
}
