#if SC_MAC_PRIVATE_RECEIVER
import SuperconnectCore
import SuperconnectMacPlatform
import SuperconnectPrivateReverseSink

enum MacPrivateReceiverCompositionError: Error {
    case invalidIdentifiers
}

/// Standard all-device composition root for the receiver. Product authorization is already resolved, while
/// identity and credential persistence are the exact objects shared with the source runtime.
@MainActor
enum MacPrivateReceiverComposition {
    static let viewOnlyContractMarker =
        "sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct"

    #if SC_INTERNAL_ROOT_TEST_ACCESS
    /// Root keeps the existing consented remote-control intent while also accepting the default
    /// Android view-only source. The selector adopts the source's exact policy before Core resolve.
    private static let viewOnlyIntent = CollaborationIntentDraft(
        localRole: .sink,
        sourceTopology: .mirror,
        sinkPresentation: .windowed,
        inputPolicy: .remoteControl,
        transportPreference: .reliable,
        topology: .direct
    )
    #else
    private static let viewOnlyIntent = CollaborationIntentDraft(
        localRole: .sink,
        sourceTopology: .mirror,
        sinkPresentation: .windowed,
        inputPolicy: .viewOnly,
        transportPreference: .reliable,
        topology: .direct
    )
    #endif

    /// Root accepts either the default view-only source or an explicitly consented remote-control
    /// source. Standard retains its exact view-only product boundary. The responder selector
    /// chooses the source's exact policy before invoking the canonical Core resolver.
    #if SC_INTERNAL_ROOT_TEST_ACCESS
    private static let viewOnlyIntentProductProfile =
        PortableCapabilityIntentProductProfile(
            localRoles: [.sink],
            sourceTopologies: [.mirror],
            sinkPresentations: [.windowed],
            inputPolicies: [.viewOnly, .remoteControl],
            transportPreferences: [.reliable],
            topologies: [.direct]
        )
    #else
    private static let viewOnlyIntentProductProfile =
        PortableCapabilityIntentProductProfile(exact: .init(viewOnlyIntent))
    #endif

    static func makeConfiguration(
        localIdentity: PortableSessionIdentity,
        authorization: MacPrivateReceiverProductAuthorization
    ) throws -> MacPrivateReceiverServiceConfiguration {
        guard let session = PortableSessionGeneration(rawValue: 1),
              let operation = PortableSessionOperationID(rawValue: 1),
              let enrollmentKey = PortableSessionArtifactID(rawValue: 1),
              let decoder = MacPrivateReceiverDecoderGeneration(rawValue: 1) else {
            throw MacPrivateReceiverCompositionError.invalidIdentifiers
        }
        #if SC_INTERNAL_ROOT_TEST_ACCESS
        // The isolated root app is reached from the Android Source through an adb reverse
        // loopback. The transport already documents allInterfaces for this explicitly
        // coordinated loopback deployment; Standard keeps the normal Wi-Fi-only listener.
        let receiverNetworkScope = MacReceiverNetworkScope.allInterfaces
        #else
        let receiverNetworkScope = MacReceiverNetworkScope.automatic
        #endif
        return .init(
            connection: .init(
                transport: try .init(
                    wired: nil,
                    wireless: .init(
                        port: MacReceiverTransportConfiguration.standardWirelessPort,
                        networkScope: receiverNetworkScope
                    ),
                    maximumPendingClients: 4,
                    retryDelaysMs: [100, 250, 500, 1_000, 2_000]
                ),
                firstSessionGeneration: session,
                firstOperationID: operation,
                localEnrollmentKey: enrollmentKey,
                origin: .mutualAuthenticationRequired,
                mediaRole: .receiver,
                localIdentity: localIdentity
            ),
            dependencies: .init(capability: .init(
                localRole: .receiver,
                desiredPeerRole: .host,
                projection: .mirror,
                authorizedCapabilities: authorization.capabilities,
                collaborationIntent: viewOnlyIntent,
                intentProductProfile: viewOnlyIntentProductProfile
            )),
            firstDecoderGeneration: decoder
        )
    }

    static func makeService(
        pairingRuntime: MacPairingRuntimeContext,
        authorization: MacPrivateReceiverProductAuthorization,
        model: MacPrivateReceiverViewModel
    ) throws -> MacPrivateReceiverService {
        let configuration = try makeConfiguration(
            localIdentity: pairingRuntime.localIdentity,
            authorization: authorization
        )
        return try MacPrivateReceiverService(
            configuration: configuration,
            pairSecretStore: pairingRuntime.pairSecretStore,
            removePairSecret: pairingRuntime.removePairSecret,
            approval: { [weak model] request, completion in
                guard let model else {
                    completion(.failure(.init("receiver_ui_unavailable")))
                    return
                }
                model.requestApproval(request, completion: completion)
            },
            videoView: model.videoView,
            callbacks: .init(
                onEvent: { [weak model] in model?.receive($0) },
                onPresentation: { [weak model] in model?.receivePresentation($0) }
            )
        )
    }
}

#endif
