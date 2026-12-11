import Foundation
import SuperconnectCore

/// Strict, value-only projection of the existing handshake Session JSON and responder
/// commands. It never owns a socket, reducer, artifact store, cryptography provider, or UI.
public enum MacPrivateSessionControlWireCodec {
    public static let maxPayloadBytes = 16 * 1_024

    public static func decode(_ payload: Data) throws -> MacPrivateSessionControlEvent {
        guard payload.count <= maxPayloadBytes else {
            throw MacPrivateSessionControlWireFailureReason.payloadTooLarge
        }
        if let value = try? PortableCapabilityIntentProfileWireCodec.decode(payload) {
            return .capabilityIntentProfile(value) }
        if let value = try? PortableCapabilityIntentWireCodec.decode(payload) {
            return .capabilityIntent(value) }
        if let value = try? PortableCapabilityWireCodec.decode(payload) {
            return .capability(value) }
        if let value = try? PortableAuthWireCodec.decode(payload) {
            guard case .auth(let proof, let challenge) = value else {
                throw MacPrivateSessionControlWireFailureReason.invalidValue }
            return .peerAuth(.init(proof: proof, peerChallenge: challenge))
        }
        if let value = try? PortableSessionHelloWireCodec.decode(payload) {
            return try decodeHello(value)
        }
        var parser = try StrictSessionJSONObjectParser(data: payload)
        let object = try parser.parse()
        let type = try requiredString("type", in: object)
        switch type {
        case "hello": throw MacPrivateSessionControlWireFailureReason.invalidValue
        case "auth": throw MacPrivateSessionControlWireFailureReason.invalidValue
        case "capability": throw MacPrivateSessionControlWireFailureReason.invalidValue
        case PortableCapabilityIntentProfileWireCodec.wireType,
             PortableCapabilityIntentWireCodec.wireType:
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        default: throw MacPrivateSessionControlWireFailureReason.unknownMessageType
        }
    }

    public static func encode(
        _ command: MacPrivateResponderSessionOutboundControl,
        expectedSessionGeneration: PortableSessionGeneration
    ) throws -> Data {
        let payload: Data
        switch command {
        case .helloAck(let message):
            try require(message.generation, expectedSessionGeneration)
            payload = try helloAck(
                identity: message.identity,
                role: message.mediaRole,
                frameMetaVersion: message.frameMetaVersion,
                authVersion: message.authVersion,
                challenge: message.challenge,
                enrollment: message.enrollment,
                enrollmentKey: message.localEnrollmentPublicKey
            )
        case .pairSecret(let message):
            try require(message.generation, expectedSessionGeneration)
            do { payload = try PortableAuthWireCodec.encode(.pairSecret(
                sealedSecret: message.encryptedSecret, pairingSalt: message.salt,
                aeadNonce: message.nonce)) }
            catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        case .authAck(let message):
            try require(message.context.generation, expectedSessionGeneration)
            do { payload = try PortableAuthWireCodec.encode(.authAck(proof: message.proof)) }
            catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        case .finalHelloAck(let message):
            try require(message.context.generation, expectedSessionGeneration)
            payload = try helloAck(
                identity: message.identity,
                role: message.mediaRole,
                frameMetaVersion: message.frameMetaVersion,
                authVersion: nil,
                challenge: nil,
                enrollment: false,
                enrollmentKey: nil
            )
        case .capability(let message):
            do { payload = try PortableCapabilityWireCodec.encodeData(message) }
            catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        case .capabilityIntentProfile(let message):
            do { payload = try PortableCapabilityIntentProfileWireCodec.encodeData(message) }
            catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        case .capabilityIntent(let message):
            do { payload = try PortableCapabilityIntentWireCodec.encodeData(message) }
            catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        case .requestKeyframe(let message):
            try require(message.generation, expectedSessionGeneration)
            guard let encoded = KeyframeRequestControl().wirePayload else {
                throw MacPrivateSessionControlWireFailureReason.invalidValue
            }
            payload = encoded
        }
        guard payload.count <= maxPayloadBytes else {
            throw MacPrivateSessionControlWireFailureReason.payloadTooLarge
        }
        return payload
    }

    private static func decodeHello(
        _ message: PortableSessionHelloMessage
    ) throws -> MacPrivateSessionControlEvent {
        guard message.kind == .hello else {
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        }
        let identity: PortableSessionIdentity
        do { identity = try PortableSessionIdentity(message.peerID) }
        catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
        guard message.frameMetaVersion.map({ $0 <= UInt16(UInt8.max) }) ?? true else {
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        }
        if message.protocolVersion >= 2 {
            guard let frameMeta = message.frameMetaVersion,
                  frameMeta >= UInt16(VideoFrameMeta.latestVersion) else {
                throw MacPrivateSessionControlWireFailureReason.invalidValue
            }
        }
        return .peerHello(.init(
            identity: identity,
            protocolVersion: message.protocolVersion,
            recordVersion: message.recordVersion,
            frameMetaVersion: message.frameMetaVersion.map(UInt8.init),
            authVersion: message.authVersion,
            pairingToken: message.pairingToken,
            peerEnrollmentPublicKey: message.enrollmentKey,
            capabilityNegotiationVersion: message.capabilityVersion,
            capabilityIntentNegotiationVersion: message.capabilityIntentVersion
        ))
    }

    private static func helloAck(
        identity: String,
        role: PortableSessionMediaRole,
        frameMetaVersion: UInt8,
        authVersion: UInt16?,
        challenge: Data?,
        enrollment: Bool,
        enrollmentKey: Data?
    ) throws -> Data {
        _ = try PortableSessionIdentity(identity)
        guard frameMetaVersion >= VideoFrameMeta.latestVersion else {
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        }
        guard challenge != nil || (authVersion == nil && !enrollment && enrollmentKey == nil),
              challenge == nil || (authVersion == 1 && enrollment == (enrollmentKey != nil)) else {
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        }
        var message = PortableSessionHelloMessage(
            kind: .helloAck, legacyRole: "mac", peerID: identity
        )
        message.authVersion = authVersion; message.recordVersion = 1
        message.capabilityVersion = 1; message.capabilityIntentVersion = 2
        message.frameMetaVersion = UInt16(frameMetaVersion); message.platform = "macos"
        let wireRole: MediaRole = role == .host ? .source : .sink
        message.supportedRoles = [wireRole]; message.acceptedRole = wireRole
        message.challenge = challenge; message.needsPairing = challenge == nil ? nil : enrollment
        message.enrollmentKey = enrollmentKey
        do { return try PortableSessionHelloWireCodec.encode(message) }
        catch { throw MacPrivateSessionControlWireFailureReason.invalidValue }
    }

    private static func require(
        _ actual: PortableSessionGeneration,
        _ expected: PortableSessionGeneration
    ) throws {
        guard actual == expected else {
            throw MacPrivateSessionControlWireFailureReason.staleSessionGeneration
        }
    }

    private static func requiredString(
        _ key: String,
        in object: [String: StrictSessionJSONValue]
    ) throws -> String {
        guard let value = object[key] else {
            throw MacPrivateSessionControlWireFailureReason.missingField
        }
        guard case .string(let text) = value, !text.isEmpty else {
            throw MacPrivateSessionControlWireFailureReason.invalidValue
        }
        return text
    }
}
