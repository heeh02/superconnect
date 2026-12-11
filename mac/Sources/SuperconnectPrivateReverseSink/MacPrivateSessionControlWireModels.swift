import Foundation
import SuperconnectCore

/// Three independent identities fence stale work without conflating a socket lifetime with the
/// Rust Session lifetime that happens to use it.
public struct MacPrivateSessionControlWireContext: Hashable, Sendable {
    public let owner: MacReceiverTransportOwnerID
    public let wireGeneration: MacReceiverWireGeneration
    public let sessionGeneration: PortableSessionGeneration

    public init(
        owner: MacReceiverTransportOwnerID,
        wireGeneration: MacReceiverWireGeneration,
        sessionGeneration: PortableSessionGeneration
    ) {
        self.owner = owner
        self.wireGeneration = wireGeneration
        self.sessionGeneration = sessionGeneration
    }
}

public struct MacPrivateResponderPeerHello: Equatable, Sendable {
    public let identity: PortableSessionIdentity
    public let protocolVersion: UInt16?
    /// Exact `recordVersion` wire fact. Mutual-authentication sessions must observe v1 before
    /// the peer hello reaches the secure Session reducer; legacy/trusted peers may leave this nil.
    public let recordVersion: UInt16?
    /// Exact `frameMetaVersion` wire fact. Legacy protocol-v1 peers may leave this nil.
    public let frameMetaVersion: UInt8?
    public let authVersion: UInt16?
    public let pairingToken: String?
    public let peerEnrollmentPublicKey: Data?
    public let capabilityNegotiationVersion: UInt16?
    public let capabilityIntentNegotiationVersion: UInt16?

    public init(
        identity: PortableSessionIdentity,
        protocolVersion: UInt16? = nil,
        recordVersion: UInt16? = nil,
        frameMetaVersion: UInt8? = nil,
        authVersion: UInt16?,
        pairingToken: String? = nil,
        peerEnrollmentPublicKey: Data?,
        capabilityNegotiationVersion: UInt16?,
        capabilityIntentNegotiationVersion: UInt16? = nil
    ) {
        self.identity = identity
        self.protocolVersion = protocolVersion
        self.recordVersion = recordVersion
        self.frameMetaVersion = frameMetaVersion
        self.authVersion = authVersion
        self.pairingToken = pairingToken
        self.peerEnrollmentPublicKey = peerEnrollmentPublicKey
        self.capabilityNegotiationVersion = capabilityNegotiationVersion
        self.capabilityIntentNegotiationVersion = capabilityIntentNegotiationVersion
    }
}

public struct MacPrivateResponderPeerAuth: Equatable, Sendable {
    public let proof: Data
    public let peerChallenge: Data

    public init(proof: Data, peerChallenge: Data) {
        self.proof = proof
        self.peerChallenge = peerChallenge
    }
}

/// Value-only input to a future responder Session binding. No artifact allocation or reducer call
/// occurs in this wire slice.
public enum MacPrivateSessionControlEvent: Equatable, Sendable {
    case peerHello(MacPrivateResponderPeerHello)
    case peerAuth(MacPrivateResponderPeerAuth)
    case capability(PortableCapabilityMessage)
    case capabilityIntentProfile(PortableCapabilityIntentPeerAdvertisement)
    case capabilityIntent(PortableCapabilityIntentMessage)
}

public struct MacPrivateSessionTaggedEvent: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let event: MacPrivateSessionControlEvent
}

public struct MacPrivateSessionOutboundControl: Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    /// Strict JSON payload only. Framing and socket admission remain outside this seam.
    public let payload: Data
}

public struct MacPrivateResponderPairSecretControl: Equatable, Sendable {
    public let generation: PortableSessionGeneration
    public let encryptedSecret: Data
    public let salt: Data
    public let nonce: Data

    public init(
        generation: PortableSessionGeneration,
        encryptedSecret: Data,
        salt: Data,
        nonce: Data
    ) {
        self.generation = generation
        self.encryptedSecret = encryptedSecret
        self.salt = salt
        self.nonce = nonce
    }
}

/// Reliable-TCP receiver feedback. The Session generation is carried only as an ownership fence;
/// the established Android source wire schema is the exact fieldless request_keyframe command.
public struct MacPrivateResponderRequestKeyframeControl: Equatable, Sendable {
    public let generation: PortableSessionGeneration

    public init(generation: PortableSessionGeneration) {
        self.generation = generation
    }
}

/// Existing responder command values remain the source of outbound identity, role and operation
/// facts. Pair-secret is the one missing schema value and is represented without crypto behavior.
public enum MacPrivateResponderSessionOutboundControl: Equatable, Sendable {
    case helloAck(MacPrivateResponderHelloAck)
    case pairSecret(MacPrivateResponderPairSecretControl)
    case authAck(MacPrivateResponderFinalAuthAck)
    case finalHelloAck(MacPrivateResponderFinalHelloAck)
    case capability(PortableCapabilityMessage)
    case capabilityIntentProfile(PortableCapabilityIntentProductAdvertisement)
    case capabilityIntent(PortableCapabilityIntentMessage)
    case requestKeyframe(MacPrivateResponderRequestKeyframeControl)
}

public enum MacPrivateSessionControlWireFailureReason: Error, Equatable, Sendable {
    case payloadTooLarge
    case invalidUTF8
    case invalidJSON
    case duplicateField
    case unknownField
    case missingField
    case invalidValue
    case invalidUInt64
    case invalidBase64
    case unknownMessageType
    case nonControlFrame
    case invalidControlFlags
    case staleSessionGeneration
    case released
}

public struct MacPrivateSessionControlWireFailure: Error, Equatable, Sendable {
    public let context: MacPrivateSessionControlWireContext
    public let reason: MacPrivateSessionControlWireFailureReason

    public init(
        context: MacPrivateSessionControlWireContext,
        reason: MacPrivateSessionControlWireFailureReason
    ) {
        self.context = context
        self.reason = reason
    }
}
