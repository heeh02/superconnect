import Foundation
import SuperconnectBaselineEntitlement
import SuperconnectCore

/// A typed failure surfaced by the UI before any display, encoder, transport, or input object exists.
enum ProjectionAuthorizationError: Error, Equatable {
    case commercialAccess
    case localRole(MediaRole)
    case projectionMode(ProjectionMode)
    case inputPolicy(InputPolicy)
    case transportProfile(TransportProfile)
    case collaborationModel
}

/// Local composition gate for one authenticated peer hello. SC-LICENSE-v2 supplies only the exact
/// effective direction set; the transport supplies the committed peer platform and complementary
/// role. Nothing from this decision enters Core, hello bytes or peer capabilities.
struct MacCommercialDirectionAdmission: Equatable, Sendable {
    private let entitlements: Entitlements
    private let expectedPeerPlatform: String?
    static let legacyAllDevice = Self(entitlements: .allDevice)

    init(entitlements: Entitlements, expectedPeerPlatform: String? = nil) {
        self.entitlements = entitlements
        self.expectedPeerPlatform = Self.normalizedPlatform(expectedPeerPlatform)
    }

    func allows(localRole: MediaRole, peerPlatform: String?, peerRole: MediaRole) -> Bool {
        guard localRole != peerRole else { return false }
        let localRoleAllowed = localRole == .source
            ? entitlements.sourceRoleAuthorized
            : entitlements.receiverRoleAuthorized
        guard localRoleAllowed else { return false }
        guard let exact = entitlements.effectiveDirectionCapabilities else {
            return entitlements.castingAuthorized
        }
        guard let reportedPlatform = Self.normalizedPlatform(peerPlatform),
              let expectedPeerPlatform, reportedPlatform == expectedPeerPlatform else {
            return false
        }
        let sourcePlatform = localRole == .source ? "macos" : expectedPeerPlatform
        let receiverPlatform = localRole == .source ? expectedPeerPlatform : "macos"
        guard let direction = CommercialDirectionCapability(
            rawValue: "screen_cast.direction.\(sourcePlatform).\(receiverPlatform)"
        ) else { return false }
        return exact.contains(direction)
    }

    func allowsSource(peerPlatform: String?, peerRole: MediaRole?) -> Bool {
        if let peerRole {
            return allows(localRole: .source, peerPlatform: peerPlatform, peerRole: peerRole)
        }
        // Protocol-v1 compatibility may omit acceptedRole and retains its explicit source->sink
        // default. A signed-v2 direction must carry the committed complementary role fact.
        guard entitlements.effectiveDirectionCapabilities == nil else { return false }
        return allows(
            localRole: .source,
            peerPlatform: peerPlatform,
            peerRole: .sink
        )
    }

    private static func normalizedPlatform(_ value: String?) -> String? {
        guard let value else { return nil }
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty, normalized.utf8.count <= 32,
              normalized.utf8.allSatisfy({
                  ($0 >= 0x61 && $0 <= 0x7a) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2d
              }) else { return nil }
        return normalized
    }
}

/// The only paid-policy seam for creating a cast session. It translates the current entitlement into
/// generic capabilities, then validates a ProjectionIntent. Downstream modules receive only the
/// authorized intent and stay completely unaware of tiers, prices, accounts, or purchase state.
struct SessionIntentAuthorizer {
    let capabilities: CastCapabilitySet
    private let collaborationProfile: CollaborationIntentProfile
    private let commercialAccessAuthorized: Bool

    init(entitlements: Entitlements) {
        var roles: Set<MediaRole> = entitlements.sourceRoleAuthorized ? [.source] : []
        if entitlements.receiverRoleAuthorized { roles.insert(.sink) }
        commercialAccessAuthorized = !roles.isEmpty
        var modes: Set<ProjectionMode> = commercialAccessAuthorized ? [.extend] : []
        var transports: Set<TransportProfile> = commercialAccessAuthorized ? [.tcp] : []

        // A sink is part of the all-device grant only. Keep the boolean capability as a second
        // fail-closed check for injected/test entitlement values; supporter and locked states can
        // never authorize a receiver session.
        if entitlements.mirrorDisplay {
            modes.insert(.mirror)
        }
        if entitlements.primaryDisplay {
            modes.insert(.primary)
        }
        if entitlements.lowLatency {
            transports.insert(.udpV2)
        }

        capabilities = CastCapabilitySet(
            localRoles: roles,
            projectionModes: modes,
            // Input return is part of the Standard Mac-source contract.
            // Request/grant control is withheld until the shared ownership protocol is active.
            inputPolicies: [.viewOnly, .remoteControl],
            transportProfiles: transports
        )
        collaborationProfile = CollaborationIntentProfile(
            localRoles: Set(roles.map(Self.collaborationRole)),
            sourceTopologies: Set(modes.map(Self.collaborationSourceTopology)),
            // These axes are required by the universal model even for a source-only session. They
            // describe the currently implemented direct receiver contract, not extra GUI features.
            sinkPresentations: [.windowed],
            inputPolicies: [.viewOnly, .remoteControl],
            transportPreferences: Set(transports.map(Self.collaborationTransport)),
            topologies: [.direct]
        )
    }

    func authorize(_ intent: ProjectionIntent) throws -> ProjectionIntent {
        guard commercialAccessAuthorized else {
            throw ProjectionAuthorizationError.commercialAccess
        }
        let draft = CollaborationIntentDraft(
            localRole: Self.collaborationRole(intent.localRole),
            sourceTopology: Self.collaborationSourceTopology(intent.mode),
            sinkPresentation: .windowed,
            inputPolicy: Self.collaborationInputPolicy(intent.inputPolicy),
            transportPreference: Self.collaborationTransport(intent.transportProfile),
            topology: .direct
        )
        do {
            // Peer capability resolution belongs after hello/capability commit. Passing the complete
            // peer profile here deliberately asks the shared core only the local product question.
            _ = try CollaborationIntentResolver.resolve(
                product: collaborationProfile,
                peer: .all,
                draft: draft
            )
        } catch let error as CollaborationIntentResolutionError {
            switch error {
            case .missingCapability(side: .product, axis: .localRole, value: _):
                throw ProjectionAuthorizationError.localRole(intent.localRole)
            case .missingCapability(side: .product, axis: .sourceTopology, value: _):
                throw ProjectionAuthorizationError.projectionMode(intent.mode)
            case .missingCapability(side: .product, axis: .inputPolicy, value: _):
                throw ProjectionAuthorizationError.inputPolicy(intent.inputPolicy)
            case .missingCapability(side: .product, axis: .transportPreference, value: _):
                throw ProjectionAuthorizationError.transportProfile(intent.transportProfile)
            default:
                throw ProjectionAuthorizationError.collaborationModel
            }
        }
        return intent
    }

    private static func collaborationRole(_ value: MediaRole) -> CollaborationLocalRole {
        value == .source ? .source : .sink
    }

    private static func collaborationSourceTopology(
        _ value: ProjectionMode
    ) -> CollaborationSourceTopology {
        switch value {
        case .extend: return .extend
        case .mirror: return .mirror
        case .primary: return .primary
        }
    }

    private static func collaborationInputPolicy(_ value: InputPolicy) -> CollaborationInputPolicy {
        switch value {
        case .viewOnly: return .viewOnly
        case .remoteControl: return .remoteControl
        case .requestControl: return .requestControl
        }
    }

    private static func collaborationTransport(
        _ value: TransportProfile
    ) -> CollaborationTransportPreference {
        switch value {
        case .tcp: return .reliable
        case .udpV2: return .lowestLatency
        case .quic: return .automatic
        }
    }
}
