import Foundation
import SuperconnectCore

public enum MacPrivateResponderSessionDriverError: Error, Equatable, Sendable {
    case initiatorConfigurationRejected
    case malformedCoreEffect
    case artifactSpaceExhausted
}

public struct MacPrivateResponderPlatformError: Error, Equatable, Sendable {
    public let code: String
    public init(_ code: String) { self.code = code }
}

public struct MacPrivateResponderOperationContext: Hashable, Sendable {
    public let generation: PortableSessionGeneration
    public let operation: PortableSessionOperationID

    public init(
        generation: PortableSessionGeneration,
        operation: PortableSessionOperationID
    ) {
        self.generation = generation
        self.operation = operation
    }
}

public struct MacPrivateResponderTimerContext: Hashable, Sendable {
    public let generation: PortableSessionGeneration
    public let token: PortableSessionTimerToken

    public init(generation: PortableSessionGeneration, token: PortableSessionTimerToken) {
        self.generation = generation
        self.token = token
    }
}

public struct MacPrivateResponderOperationCompletion<Value> {
    public let context: MacPrivateResponderOperationContext
    public let result: Result<Value, MacPrivateResponderPlatformError>

    public init(
        context: MacPrivateResponderOperationContext,
        result: Result<Value, MacPrivateResponderPlatformError>
    ) {
        self.context = context
        self.result = result
    }
}

public struct MacPrivateResponderGenerationCompletion<Value> {
    public let generation: PortableSessionGeneration
    public let result: Result<Value, MacPrivateResponderPlatformError>

    public init(
        generation: PortableSessionGeneration,
        result: Result<Value, MacPrivateResponderPlatformError>
    ) {
        self.generation = generation
        self.result = result
    }
}

public enum MacPrivateResponderCredentialRead: Equatable, Sendable {
    case missing
    case present(Data)
    case unavailable
}

/// Wire-ready enrollment fields produced by the injected cryptography effect. Keeping the three
/// values typed prevents a transport adapter from guessing how an opaque blob should become the
/// existing `pair_secret` JSON schema.
public struct MacPrivateResponderPairSecretEnvelope: Equatable, Sendable {
    public let encryptedSecret: Data
    public let salt: Data
    public let nonce: Data

    public init(encryptedSecret: Data, salt: Data, nonce: Data) {
        self.encryptedSecret = encryptedSecret
        self.salt = salt
        self.nonce = nonce
    }
}

public struct MacPrivateResponderEnrollmentMaterial: Equatable, Sendable {
    public let candidateCredential: Data
    public let challenge: Data
    public let envelope: MacPrivateResponderPairSecretEnvelope
    public let localEnrollmentPublicKey: Data

    public init(
        candidateCredential: Data,
        challenge: Data,
        envelope: MacPrivateResponderPairSecretEnvelope,
        localEnrollmentPublicKey: Data
    ) {
        self.candidateCredential = candidateCredential
        self.challenge = challenge
        self.envelope = envelope
        self.localEnrollmentPublicKey = localEnrollmentPublicKey
    }
}

public struct MacPrivateResponderEnrollmentRequest: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let localIdentity: String
    public let peerIdentity: String
    public let peerEnrollmentPublicKey: Data
}

public struct MacPrivateResponderPeerProofRequest: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let localIdentity: String
    public let peerIdentity: String
    public let credential: Data
    public let challenge: Data
    public let proof: Data
}

public struct MacPrivateResponderMutualProofRequest: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let localIdentity: String
    public let peerIdentity: String
    public let credential: Data
    public let peerChallenge: Data
}

public struct MacPrivateResponderHelloAck: Equatable, Sendable {
    public let generation: PortableSessionGeneration
    public let identity: String
    public let mediaRole: PortableSessionMediaRole
    public let frameMetaVersion: UInt8
    public let authVersion: UInt16?
    public let challenge: Data?
    public let enrollment: Bool
    public let localEnrollmentPublicKey: Data?

    public init(
        generation: PortableSessionGeneration,
        identity: String,
        mediaRole: PortableSessionMediaRole,
        frameMetaVersion: UInt8 = VideoFrameMeta.latestVersion,
        authVersion: UInt16?,
        challenge: Data?,
        enrollment: Bool,
        localEnrollmentPublicKey: Data?
    ) {
        self.generation = generation
        self.identity = identity
        self.mediaRole = mediaRole
        self.frameMetaVersion = frameMetaVersion
        self.authVersion = authVersion
        self.challenge = challenge
        self.enrollment = enrollment
        self.localEnrollmentPublicKey = localEnrollmentPublicKey
    }
}

public struct MacPrivateResponderFinalAuthAck: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let proof: Data

    public init(context: MacPrivateResponderOperationContext, proof: Data) {
        self.context = context
        self.proof = proof
    }
}

public struct MacPrivateResponderFinalHelloAck: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let identity: String
    public let mediaRole: PortableSessionMediaRole
    public let frameMetaVersion: UInt8

    public init(
        context: MacPrivateResponderOperationContext,
        identity: String,
        mediaRole: PortableSessionMediaRole,
        frameMetaVersion: UInt8 = VideoFrameMeta.latestVersion
    ) {
        self.context = context
        self.identity = identity
        self.mediaRole = mediaRole
        self.frameMetaVersion = frameMetaVersion
    }
}

public struct MacPrivateResponderCapabilityRequest: Equatable, Sendable {
    public let context: MacPrivateResponderOperationContext
    public let peerIdentity: String
    public let mediaRole: PortableSessionMediaRole
}

public protocol MacPrivateResponderTransportDriving: AnyObject {
    /// Binds the one Rust-owned frame sealer to the transport adapter. Production adapters must
    /// use this closure for every outbound post-handshake record; test doubles may keep the
    /// compatibility default below.
    func bindSecureFrameSealer(
        _ sealer: @escaping (
            UInt8,
            UInt8,
            Data
        ) -> Result<Data, MacPrivateResponderPlatformError>
    )
    func open(
        context: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    )
    func sendHelloAck(
        _ message: MacPrivateResponderHelloAck,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    )
    func sendEnrollment(
        envelope: MacPrivateResponderPairSecretEnvelope,
        generation: PortableSessionGeneration,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    )
    func submitFinalAuthAck(
        _ message: MacPrivateResponderFinalAuthAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    )
    func submitFinalHelloAck(
        _ message: MacPrivateResponderFinalHelloAck,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    )
    func close(generation: PortableSessionGeneration)
}

public extension MacPrivateResponderTransportDriving {
    func bindSecureFrameSealer(
        _ sealer: @escaping (
            UInt8,
            UInt8,
            Data
        ) -> Result<Data, MacPrivateResponderPlatformError>
    ) {}
}

public protocol MacPrivateResponderTimerDriving: AnyObject {
    func arm(
        context: MacPrivateResponderTimerContext,
        fire: @escaping (MacPrivateResponderTimerContext) -> Void
    )
    func cancel(context: MacPrivateResponderTimerContext)
}

public protocol MacPrivateResponderCredentialStore: AnyObject {
    func load(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<MacPrivateResponderCredentialRead>
        ) -> Void
    )
    func write(
        context: MacPrivateResponderOperationContext,
        peer: String,
        credential: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    )
    func cancelWrite(context: MacPrivateResponderOperationContext)
}

public protocol MacPrivateResponderEnrollmentApproving: AnyObject {
    func requestApproval(
        context: MacPrivateResponderOperationContext,
        peer: String,
        peerEnrollmentPublicKey: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    )
}

public protocol MacPrivateResponderCryptography: AnyObject {
    func prepareEnrollment(
        _ request: MacPrivateResponderEnrollmentRequest,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<MacPrivateResponderEnrollmentMaterial>
        ) -> Void
    )
    func generateChallenge(
        context: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    )
    func verifyPeerProof(
        _ request: MacPrivateResponderPeerProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    )
    func createMutualProof(
        _ request: MacPrivateResponderMutualProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    )
}

public protocol MacPrivateResponderAdmissionDriving: AnyObject {
    func claim(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>
        ) -> Void
    )
    func release(
        generation: PortableSessionGeneration,
        claim: PortableSessionAdmissionClaimID
    )
}

public protocol MacPrivateResponderCapabilityCommitting: AnyObject {
    func commit(
        _ request: MacPrivateResponderCapabilityRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    )
}

/// Handshake-only typed surface owned by the coordinator. The Session effect executor continues to
/// see only `MacPrivateResponderCapabilityCommitting`, while both references target one object.
public protocol MacPrivateResponderCapabilityNegotiating:
    MacPrivateResponderCapabilityCommitting {
    var outbound: ((PortableCapabilityMessage) -> Void)? { get set }
    var intentOutbound: ((PortableCapabilityIntentOutbound) -> Void)? { get set }
    /// Exact Rust-resolved intent binding. Nil means legacy capability negotiation or no
    /// committed input policy; adapters must not infer remote control from product bits.
    var intentBinding: PortableCapabilityIntentBinding? { get }
    /// Exact peer-advertised input policy from the committed v2 profile. This is the source-side
    /// fact; `intentBinding.localIntent` is the Mac sink intent and must not stand in for it.
    var peerInputPolicy: CollaborationInputPolicy? { get }
    func observePeerHello(
        negotiationVersion: UInt16?,
        intentNegotiationVersion: UInt16?
    )
    func receive(_ message: PortableCapabilityMessage)
    func receiveIntentProfile(_ message: PortableCapabilityIntentPeerAdvertisement)
    func receiveIntent(_ message: PortableCapabilityIntentMessage)
}

public extension MacPrivateResponderCapabilityNegotiating {
    var intentBinding: PortableCapabilityIntentBinding? { nil }
    var peerInputPolicy: CollaborationInputPolicy? { nil }
}

public extension MacPrivateResponderCapabilityNegotiating {
    func observePeerHello(negotiationVersion: UInt16?) {
        observePeerHello(
            negotiationVersion: negotiationVersion,
            intentNegotiationVersion: nil
        )
    }
}

/// Narrow outbound seam implemented by the same owner-scoped transport adapter used by Session.
public protocol MacPrivateResponderCapabilityOutboundSending: AnyObject {
    func sendCapability(
        _ message: PortableCapabilityMessage,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    )
    func sendCapabilityIntent(
        _ message: PortableCapabilityIntentOutbound,
        completion: @escaping (MacPrivateResponderGenerationCompletion<Void>) -> Void
    )
}

public protocol MacPrivateResponderSessionObserving: AnyObject {
    func capabilitiesCommitted(generation: PortableSessionGeneration)
    func cachedCredentialAuthenticationFailed(
        generation: PortableSessionGeneration,
        peer: PortableSessionIdentity
    )
    func sessionReady(generation: PortableSessionGeneration)
    func sessionStreaming(generation: PortableSessionGeneration)
    func sessionClosed(generation: PortableSessionGeneration)
    func sessionFatal(
        generation: PortableSessionGeneration,
        reason: PortableSessionFatalReason
    )
}

public extension MacPrivateResponderSessionObserving {
    func capabilitiesCommitted(generation _: PortableSessionGeneration) {}
    func cachedCredentialAuthenticationFailed(
        generation _: PortableSessionGeneration,
        peer _: PortableSessionIdentity
    ) {}
}
