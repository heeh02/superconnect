import SuperconnectCore

/// Validate the local casting request before allocating display, encoder or input owners.
enum ProjectionAuthorizationError: Error, Equatable {
    case localRole(MediaRole)
    case projectionMode(ProjectionMode)
    case inputPolicy(InputPolicy)
    case transportProfile(TransportProfile)
    case collaborationModel
}

enum SessionIntentAuthorizer {
    private static let collaborationProfile = CollaborationIntentProfile(
        localRoles: [.source, .sink],
        sourceTopologies: [.extend, .mirror, .primary],
        sinkPresentations: [.windowed],
        inputPolicies: [.viewOnly, .remoteControl],
        transportPreferences: [.reliable, .lowestLatency],
        topologies: [.direct]
    )

    static func authorize(_ intent: ProjectionIntent) throws -> ProjectionIntent {
        // The portable draft maps QUIC to lowestLatency. This app only implements UDP and TCP.
        guard intent.transportProfile != .quic else {
            throw ProjectionAuthorizationError.transportProfile(.quic)
        }
        let draft = CollaborationIntentDraft(projectionIntent: intent)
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
}
