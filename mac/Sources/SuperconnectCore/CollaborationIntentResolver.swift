import Foundation
import SuperconnectCoreFFI

/// Thin platform facade over the portable collaboration-intent resolver.
public enum CollaborationIntentResolver {
    public static func resolve(
        product: CollaborationIntentProfile,
        peer: CollaborationIntentProfile,
        draft: CollaborationIntentDraft
    ) throws -> CollaborationResolvedIntent {
        return try resolveWithRust(product: product, peer: peer, draft: draft)
    }
}

private extension CollaborationIntentResolver {
    static func resolveWithRust(
        product: CollaborationIntentProfile,
        peer: CollaborationIntentProfile,
        draft: CollaborationIntentDraft
    ) throws -> CollaborationResolvedIntent {
        _ = RustWireRuntime.verifiedABI
        var productValue = ffiProfile(product)
        var peerValue = ffiProfile(peer)
        var draftValue = ffiDraft(draft)
        var resolved = ScCollaborationIntentResolvedV1()
        resolved.struct_size = UInt32(MemoryLayout<ScCollaborationIntentResolvedV1>.size)
        resolved.api_version = UInt32(SC_API_VERSION_V1)
        var error = ScCollaborationIntentErrorV1()
        error.struct_size = UInt32(MemoryLayout<ScCollaborationIntentErrorV1>.size)
        error.api_version = UInt32(SC_API_VERSION_V1)

        let status = sc_collaboration_intent_resolve_v1(
            &productValue,
            &peerValue,
            &draftValue,
            &resolved,
            &error
        )
        if status == SC_OK {
            guard
                let localRole = CollaborationLocalRole(rawValue: resolved.local_role),
                let sourceTopology = CollaborationSourceTopology(rawValue: resolved.source_topology),
                let sinkPresentation = CollaborationSinkPresentation(rawValue: resolved.sink_presentation),
                let inputPolicy = CollaborationInputPolicy(rawValue: resolved.input_policy),
                let transport = CollaborationTransportPreference(rawValue: resolved.transport_preference),
                let topology = CollaborationTopology(rawValue: resolved.topology)
            else { throw CollaborationIntentResolutionError.coreFailure }
            return CollaborationResolvedIntent(CollaborationIntentDraft(
                localRole: localRole,
                sourceTopology: sourceTopology,
                sinkPresentation: sinkPresentation,
                inputPolicy: inputPolicy,
                transportPreference: transport,
                topology: topology
            ))
        }
        guard status == SC_COLLABORATION_INTENT_REJECTED else {
            if status == SC_INVALID_ARGUMENT {
                throw CollaborationIntentResolutionError.invalidProfile
            }
            throw CollaborationIntentResolutionError.coreFailure
        }
        if error.error_type == UInt8(SC_COLLABORATION_INTENT_ERROR_INVALID_COMBINATION) {
            throw CollaborationIntentResolutionError.invalidCombination
        }
        guard
            error.error_type == UInt8(SC_COLLABORATION_INTENT_ERROR_MISSING_CAPABILITY),
            let side = CollaborationCapabilitySide(rawValue: error.side),
            let axis = CollaborationIntentAxis(rawValue: error.axis)
        else { throw CollaborationIntentResolutionError.coreFailure }
        throw CollaborationIntentResolutionError.missingCapability(
            side: side,
            axis: axis,
            value: error.value
        )
    }

    static func ffiProfile(_ profile: CollaborationIntentProfile) -> ScCollaborationIntentProfileV1 {
        var value = ScCollaborationIntentProfileV1()
        value.struct_size = UInt32(MemoryLayout<ScCollaborationIntentProfileV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.capabilities = profile.rawValue
        value.reserved = 0
        return value
    }

    static func ffiDraft(_ draft: CollaborationIntentDraft) -> ScCollaborationIntentDraftV1 {
        var value = ScCollaborationIntentDraftV1()
        value.struct_size = UInt32(MemoryLayout<ScCollaborationIntentDraftV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        value.local_role = draft.localRole.rawValue
        value.source_topology = draft.sourceTopology.rawValue
        value.sink_presentation = draft.sinkPresentation.rawValue
        value.input_policy = draft.inputPolicy.rawValue
        value.transport_preference = draft.transportPreference.rawValue
        value.topology = draft.topology.rawValue
        value.reserved1 = 0
        return value
    }
}
