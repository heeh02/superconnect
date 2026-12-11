import XCTest
@testable import SuperconnectCore

final class CollaborationIntentResolverTests: XCTestCase {
    private let sourceProduct = CollaborationIntentProfile(
        localRoles: [.source],
        sourceTopologies: [.extend],
        sinkPresentations: [.windowed],
        inputPolicies: [.viewOnly, .remoteControl],
        transportPreferences: [.reliable],
        topologies: [.direct]
    )

    private let receiverPeer = CollaborationIntentProfile(
        localRoles: [.sink],
        sourceTopologies: [.extend],
        sinkPresentations: [.windowed],
        inputPolicies: [.viewOnly, .remoteControl],
        transportPreferences: [.reliable],
        topologies: [.direct]
    )

    func testResolvesReachableSourceExtension() throws {
        let draft = CollaborationIntentDraft(
            localRole: .source,
            sourceTopology: .extend,
            sinkPresentation: .windowed,
            inputPolicy: .remoteControl,
            transportPreference: .reliable,
            topology: .direct
        )

        XCTAssertEqual(
            try CollaborationIntentResolver.resolve(
                product: sourceProduct,
                peer: receiverPeer,
                draft: draft
            ),
            CollaborationResolvedIntent(draft)
        )
    }

    func testProductCapabilityFailureNamesExactAxis() {
        let draft = CollaborationIntentDraft(
            localRole: .source,
            sourceTopology: .mirror,
            sinkPresentation: .windowed,
            inputPolicy: .remoteControl,
            transportPreference: .reliable,
            topology: .direct
        )

        XCTAssertThrowsError(
            try CollaborationIntentResolver.resolve(
                product: sourceProduct,
                peer: receiverPeer,
                draft: draft
            )
        ) { error in
            XCTAssertEqual(
                error as? CollaborationIntentResolutionError,
                .missingCapability(side: .product, axis: .sourceTopology, value: 2)
            )
        }
    }

    func testPeerCapabilityFailureNamesExactAxis() {
        let viewOnlyPeer = CollaborationIntentProfile(
            localRoles: [.sink],
            sourceTopologies: [.extend],
            sinkPresentations: [.windowed],
            inputPolicies: [.viewOnly],
            transportPreferences: [.reliable],
            topologies: [.direct]
        )
        let draft = CollaborationIntentDraft(
            localRole: .source,
            sourceTopology: .extend,
            sinkPresentation: .windowed,
            inputPolicy: .remoteControl,
            transportPreference: .reliable,
            topology: .direct
        )

        XCTAssertThrowsError(
            try CollaborationIntentResolver.resolve(
                product: sourceProduct,
                peer: viewOnlyPeer,
                draft: draft
            )
        ) { error in
            XCTAssertEqual(
                error as? CollaborationIntentResolutionError,
                .missingCapability(side: .peer, axis: .inputPolicy, value: 2)
            )
        }
    }

    func testRelayRequiresRelayedTopology() {
        let all = CollaborationIntentProfile.all
        let draft = CollaborationIntentDraft(
            localRole: .relay,
            sourceTopology: .extend,
            sinkPresentation: .windowed,
            inputPolicy: .viewOnly,
            transportPreference: .automatic,
            topology: .direct
        )

        XCTAssertThrowsError(
            try CollaborationIntentResolver.resolve(product: all, peer: all, draft: draft)
        ) { error in
            XCTAssertEqual(error as? CollaborationIntentResolutionError, .invalidCombination)
        }
    }

    func testInvalidProfileFFIStatusMapsToInvalidProfile() {
        let invalidPeer = CollaborationIntentProfile(
            localRoles: [],
            sourceTopologies: [.extend],
            sinkPresentations: [.windowed],
            inputPolicies: [.viewOnly],
            transportPreferences: [.reliable],
            topologies: [.direct]
        )
        XCTAssertThrowsError(
            try CollaborationIntentResolver.resolve(
                product: sourceProduct,
                peer: invalidPeer,
                draft: .legacyV1
            )
        ) { error in
            XCTAssertEqual(error as? CollaborationIntentResolutionError, .invalidProfile)
        }
    }
}
