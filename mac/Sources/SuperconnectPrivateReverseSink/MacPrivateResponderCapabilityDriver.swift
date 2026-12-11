import SuperconnectCore

/// Private responder adapter for typed capability effects. It sequences strict peer values but
/// performs no JSON, socket, Session, entitlement, UI, or negotiation decision work.
public final class MacPrivateResponderCapabilityDriver:
    MacPrivateResponderCapabilityNegotiating {
    public struct Configuration: Equatable, Sendable {
        public let localRole: PortableCapabilityRole
        public let desiredPeerRole: PortableCapabilityRole
        public let projection: PortableCapabilityProjection
        public let authorizedCapabilities: PortableCapabilityAuthorization
        public let collaborationIntent: CollaborationIntentDraft
        public let intentProductProfile: PortableCapabilityIntentProductProfile

        public init(
            localRole: PortableCapabilityRole,
            desiredPeerRole: PortableCapabilityRole,
            projection: PortableCapabilityProjection,
            authorizedCapabilities: PortableCapabilityAuthorization,
            collaborationIntent: CollaborationIntentDraft? = nil,
            intentProductProfile: PortableCapabilityIntentProductProfile? = nil
        ) {
            self.localRole = localRole
            self.desiredPeerRole = desiredPeerRole
            self.projection = projection
            self.authorizedCapabilities = authorizedCapabilities
            let selected = collaborationIntent ?? .init(
                localRole: localRole == .host ? .source : .sink,
                sourceTopology: Self.source(projection),
                sinkPresentation: .windowed,
                inputPolicy: .remoteControl,
                transportPreference: .reliable,
                topology: .direct
            )
            self.collaborationIntent = selected
            self.intentProductProfile = intentProductProfile
                ?? .init(exact: .init(selected))
        }

        static func source(
            _ value: PortableCapabilityProjection
        ) -> CollaborationSourceTopology {
            switch value {
            case .extend: .extend
            case .mirror: .mirror
            case .primary: .primary
            }
        }
    }

    public var outbound: ((PortableCapabilityMessage) -> Void)?
    public var intentOutbound: ((PortableCapabilityIntentOutbound) -> Void)?
    public var observedEffect: ((PortableCapabilityEffect) -> Void)?
    public var observedIntentEffect: ((PortableCapabilityIntentEffect) -> Void)?
    public private(set) var intentBinding: PortableCapabilityIntentBinding? = nil
    public private(set) var peerInputPolicy: CollaborationInputPolicy? = nil

    private struct Hello: Equatable {
        let legacyVersion: UInt16?
        let intentVersion: UInt16?
    }

    private enum HelloState: Equatable {
        case unobserved
        case observed(Hello)
    }

    private enum Path: Equatable { case undecided, legacy, intent }

    private enum IntentPhase: Equatable {
        case awaitingProfile
        case awaitingOffer
        case bufferedOffer
        case applyingOffer
        case awaitingCommit
        case applyingCommit
        case finished
    }

    private let configuration: Configuration
    private var hello = HelloState.unobserved
    private var path = Path.undecided
    private var intentPhase = IntentPhase.awaitingProfile
    private var pendingMessage: PortableCapabilityMessage?
    private var legacyRuntime: PortableCapabilityRuntime?
    private var peerIntentProfile: PortableCapabilityIntentPeerAdvertisement?
    private var pendingIntentMessage: PortableCapabilityIntentMessage?
    private var intentRuntime: PortableCapabilityIntentNegotiation?
    /// The selector's local intent is selected from the source's exact advertised intent. The
    /// product profile remains the local allow-list; Core still rejects any selected policy that
    /// the product did not advertise.
    private var selectedIntent: PortableCapabilityIntentResolved?
    private var request: MacPrivateResponderCapabilityRequest?
    private var completion: ((MacPrivateResponderOperationCompletion<Void>) -> Void)?
    private var poisoned = false
    private var finished = false

    public init(configuration: Configuration) throws {
        let required: PortableCapabilityAuthorization = [
            .init(role: configuration.localRole),
            .init(projection: configuration.projection),
            .transportTCP,
        ]
        let intent = configuration.collaborationIntent
        let expectedIntentRole: CollaborationLocalRole = configuration.localRole == .host
            ? .source : .sink
        guard configuration.localRole != configuration.desiredPeerRole,
              configuration.authorizedCapabilities.rawValue
                & ~PortableCapabilityAuthorization.known.rawValue == 0,
              configuration.authorizedCapabilities.isSuperset(of: required),
              intent.localRole == expectedIntentRole,
              intent.sourceTopology == Configuration.source(configuration.projection),
              intent.localRole != .relay else {
            throw PortableCapabilityError.invalidConfiguration
        }
        self.configuration = configuration
    }

    public func observePeerHello(
        negotiationVersion: UInt16?,
        intentNegotiationVersion: UInt16?
    ) {
        guard !finished else { return }
        let value = Hello(
            legacyVersion: negotiationVersion,
            intentVersion: intentNegotiationVersion
        )
        switch hello {
        case .unobserved:
            hello = .observed(value)
        case .observed(let previous) where previous == value:
            break
        case .observed:
            poisoned = true
        }
        beginIfReady()
    }

    public func receive(_ message: PortableCapabilityMessage) {
        guard !finished else { return }
        guard path != .intent else {
            poison("legacy_capability_entered_intent_v2")
            return
        }
        guard intentPhase == .awaitingProfile,
              peerIntentProfile == nil, pendingIntentMessage == nil else {
            poison("legacy_capability_mixed_with_intent_v2")
            return
        }
        if let legacyRuntime {
            applyLegacy(.message(message), to: legacyRuntime)
            return
        }
        store(message, in: &pendingMessage, conflict: "capability_pending_message_conflict")
    }

    public func receiveIntentProfile(_ message: PortableCapabilityIntentPeerAdvertisement) {
        guard !finished else { return }
        guard path != .legacy else {
            poison("capability_intent_profile_entered_legacy")
            return
        }
        guard pendingMessage == nil else {
            poison("capability_intent_profile_mixed_with_legacy")
            return
        }
        guard intentPhase == .awaitingProfile, peerIntentProfile == nil else {
            poison("capability_intent_profile_duplicate")
            return
        }
        peerIntentProfile = message
        intentPhase = .awaitingOffer
        beginIfReady()
    }

    public func receiveIntent(_ message: PortableCapabilityIntentMessage) {
        guard !finished else { return }
        guard path != .legacy else {
            poison("capability_intent_transaction_entered_legacy")
            return
        }
        guard pendingMessage == nil else {
            poison("capability_intent_transaction_mixed_with_legacy")
            return
        }
        guard peerIntentProfile != nil else {
            poison("capability_intent_transaction_before_profile")
            return
        }
        switch intentPhase {
        case .awaitingOffer:
            guard message.kind == .offer, pendingIntentMessage == nil else {
                poison("capability_intent_transaction_out_of_order")
                return
            }
            if let intentRuntime {
                intentPhase = .applyingOffer
                applyIntent(.message(message), to: intentRuntime)
            } else {
                pendingIntentMessage = message
                intentPhase = .bufferedOffer
            }
        case .awaitingCommit:
            guard message.kind == .commit else {
                poison("capability_intent_transaction_out_of_order")
                return
            }
            guard let intentRuntime else {
                poison("capability_intent_runtime_missing")
                return
            }
            intentPhase = .applyingCommit
            applyIntent(.message(message), to: intentRuntime)
        case .awaitingProfile, .bufferedOffer, .applyingOffer, .applyingCommit, .finished:
            poison("capability_intent_transaction_duplicate_or_out_of_order")
        }
    }

    public func commit(
        _ request: MacPrivateResponderCapabilityRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        guard self.request == nil, !finished,
              role(request.mediaRole) == configuration.localRole,
              !request.peerIdentity.isEmpty else {
            completion(.init(
                context: request.context,
                result: .failure(.init("capability_commit_rejected"))
            ))
            return
        }
        self.request = request
        self.completion = completion
        guard !poisoned else {
            finish(.failure(.init("capability_driver_poisoned")))
            return
        }
        beginIfReady()
    }
}

private extension MacPrivateResponderCapabilityDriver {
    func beginIfReady() {
        guard request != nil, case .observed(let hello) = hello else { return }
        if path == .undecided {
            if hello.intentVersion == PortableCapabilityIntentWireCodec.negotiationVersion {
                guard pendingMessage == nil else {
                    poison("legacy_capability_pending_when_intent_v2_selected")
                    return
                }
                path = .intent
            } else {
                beginLegacy(version: hello.legacyVersion)
                return
            }
        }
        if path == .intent {
            beginIntentIfReady()
        } else if path == .undecided {
            beginLegacy(version: hello.legacyVersion)
        }
    }

    func beginLegacy(version: UInt16?) {
        guard intentPhase == .awaitingProfile,
              peerIntentProfile == nil, pendingIntentMessage == nil else {
            poison("capability_intent_message_without_v2_advertisement")
            return
        }
        guard let request,
              let generation = PortableCapabilityGeneration(
                rawValue: request.context.generation.rawValue) else {
            finish(.failure(.init("capability_generation_invalid")))
            return
        }
        do {
            let runtime = try PortableCapabilityRuntime(configuration: .init(
                generation: generation,
                side: .selector,
                localRole: configuration.localRole,
                desiredPeerRole: configuration.desiredPeerRole,
                projection: configuration.projection,
                transport: .tcp,
                authorizedCapabilities: configuration.authorizedCapabilities
            ))
            path = .legacy
            legacyRuntime = runtime
            applyLegacy(.peerHello(negotiationVersion: version), to: runtime)
            if !finished, let pendingMessage {
                self.pendingMessage = nil
                applyLegacy(.message(pendingMessage), to: runtime)
            }
        } catch {
            finish(.failure(.init("capability_runtime_unavailable")))
        }
    }

    func beginIntentIfReady() {
        guard path == .intent else { return }
        guard intentRuntime == nil else { return }
        guard let peerProfile = peerIntentProfile,
              intentPhase == .awaitingOffer || intentPhase == .bufferedOffer else { return }
        let expectedPeerRole: PortableCapabilityIntentRole = configuration.desiredPeerRole == .host
            ? .source : .sink
        guard peerProfile.senderRole == expectedPeerRole else {
            poison("capability_intent_profile_role_mismatch")
            return
        }
        guard let peerInputPolicy = Self.exactPeerInputPolicy(peerProfile) else {
            finish(.failure(.init("capability_intent_peer_input_policy_not_exact")))
            return
        }
        let configuredIntent = configuration.collaborationIntent
        let localIntent = PortableCapabilityIntentResolved(
            localRole: configuredIntent.localRole,
            sourceTopology: configuredIntent.sourceTopology,
            sinkPresentation: configuredIntent.sinkPresentation,
            inputPolicy: peerInputPolicy,
            transportPreference: configuredIntent.transportPreference,
            topology: configuredIntent.topology
        )
        selectedIntent = localIntent
        let localProfile = PortableCapabilityIntentProductAdvertisement(
            generation: peerProfile.generation,
            senderRole: localIntent.localRole,
            productProfile: configuration.intentProductProfile
        )
        do {
            let runtime = try PortableCapabilityIntentNegotiation(config: .init(
                generation: peerProfile.generation,
                productCapabilities: configuration.intentProductProfile.capabilityBits,
                peerCapabilities: peerProfile.capabilityBits,
                side: .selector,
                desiredPeerRole: expectedPeerRole,
                intent: localIntent
            ))
            path = .intent
            intentRuntime = runtime
            applyIntent(.peerHello(
                generation: peerProfile.generation,
                negotiationVersion: PortableCapabilityIntentWireCodec.negotiationVersion
            ), to: runtime)
            guard !finished else { return }
            intentOutbound?(.profile(localProfile))
            if !finished, let pendingIntentMessage {
                self.pendingIntentMessage = nil
                intentPhase = .applyingOffer
                applyIntent(.message(pendingIntentMessage), to: runtime)
            }
        } catch {
            finish(.failure(.init("capability_intent_runtime_unavailable")))
        }
    }

    func applyLegacy(_ event: PortableCapabilityEvent, to runtime: PortableCapabilityRuntime) {
        do {
            for effect in try runtime.apply(event) {
                observedEffect?(effect)
                executeLegacy(effect)
            }
        } catch {
            finish(.failure(.init("capability_reducer_failure")))
        }
    }

    func applyIntent(
        _ event: PortableCapabilityIntentEvent,
        to runtime: PortableCapabilityIntentNegotiation
    ) {
        do {
            for effect in try runtime.apply(event) {
                guard !finished else { break }
                observedIntentEffect?(effect)
                guard !finished else { break }
                executeIntent(effect)
            }
        } catch {
            finish(.failure(.init("capability_intent_reducer_failure")))
        }
    }

    func executeLegacy(_ effect: PortableCapabilityEffect) {
        switch effect {
        case .send(let message):
            outbound?(message)
        case .committed, .rejected:
            break
        case .connected(let binding):
            let legacy = hello == .observed(.init(legacyVersion: nil, intentVersion: nil))
            let valid = binding.localRole == configuration.localRole
                && binding.peerRole == configuration.desiredPeerRole
                && binding.projection == (legacy ? .extend : configuration.projection)
                && binding.transport == .tcp
                && binding.negotiated == !legacy
            finish(valid
                ? .success(())
                : .failure(.init("capability_binding_mismatch")))
        case .fatal:
            finish(.failure(.init("capability_negotiation_fatal")))
        }
    }

    func executeIntent(_ effect: PortableCapabilityIntentEffect) {
        switch effect {
        case .send(let message):
            guard intentPhase == .applyingOffer, message.kind == .selection else {
                finish(.failure(.init("capability_intent_unexpected_send")))
                return
            }
            intentPhase = .awaitingCommit
            intentOutbound?(.transaction(message))
        case .committed:
            guard intentPhase == .applyingCommit else {
                finish(.failure(.init("capability_intent_unexpected_commit_effect")))
                return
            }
        case .rejected:
            finish(.failure(.init("capability_intent_negotiation_rejected")))
        case .connected(let binding):
            let expectedPeer: PortableCapabilityIntentRole = configuration.desiredPeerRole == .host
                ? .source : .sink
            guard let expected = selectedIntent,
                  let peerInputPolicy = Self.exactPeerInputPolicy(peerIntentProfile) else {
                finish(.failure(.init("capability_intent_binding_mismatch")))
                return
            }
            let valid = intentPhase == .applyingCommit
                && binding.localIntent == expected
                && binding.peerRole == expectedPeer
                && binding.negotiated
                && peerInputPolicy == expected.inputPolicy
            if valid {
                intentBinding = binding
                self.peerInputPolicy = peerInputPolicy
            }
            finish(valid
                ? .success(())
                : .failure(.init("capability_intent_binding_mismatch")))
        case .fatal:
            finish(.failure(.init("capability_intent_negotiation_fatal")))
        }
    }

    func store<Value: Equatable>(
        _ value: Value,
        in pending: inout Value?,
        conflict: String
    ) {
        if let pending {
            if pending != value { poison(conflict) }
        } else {
            pending = value
        }
    }

    func poison(_ code: String) {
        poisoned = true
        if request != nil { finish(.failure(.init(code))) }
    }

    static func exactPeerInputPolicy(
        _ profile: PortableCapabilityIntentPeerAdvertisement?
    ) -> CollaborationInputPolicy? {
        guard let profile else { return nil }
        let policies = CollaborationInputPolicy.allCases.filter { policy in
            let bit = UInt64(1) << (24 + UInt64(policy.rawValue - 1))
            return profile.peerProfile.axes.inputPolicyBits == bit
        }
        return policies.count == 1 ? policies[0] : nil
    }

    func finish(_ result: Result<Void, MacPrivateResponderPlatformError>) {
        guard !finished, let request, let completion else { return }
        finished = true
        intentPhase = .finished
        self.completion = nil
        completion(.init(context: request.context, result: result))
    }

    func role(_ value: PortableSessionMediaRole) -> PortableCapabilityRole {
        value == .host ? .host : .receiver
    }
}
