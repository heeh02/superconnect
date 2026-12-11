import Foundation

public enum MacCommercialDeviceProofOperation: UInt8, Sendable {
    case enroll = 1
    case refresh = 2
}

public struct MacCommercialDeviceProofChallenge: Equatable, Sendable {
    public let id: String
    public let operation: MacCommercialDeviceProofOperation
    public let audience: String
    public let nonce: Data
    public let expiresAtUnixSeconds: UInt64

    public init(
        id: String,
        operation: MacCommercialDeviceProofOperation,
        audience: String,
        nonce: Data,
        expiresAtUnixSeconds: UInt64
    ) {
        self.id = id
        self.operation = operation
        self.audience = audience
        self.nonce = nonce
        self.expiresAtUnixSeconds = expiresAtUnixSeconds
    }
}

public struct MacCommercialDeviceProofSubmission: Equatable, Sendable {
    public let challengeID: String
    public let publicKeySEC1: Data
    public let signatureDER: Data

    public init(challengeID: String, publicKeySEC1: Data, signatureDER: Data) {
        self.challengeID = challengeID
        self.publicKeySEC1 = publicKeySEC1
        self.signatureDER = signatureDER
    }
}

public enum MacCommercialDeviceProofError: Error, Equatable {
    case unconfigured
    case identifier
    case audience
    case nonce
    case time
    case publicKey
    case signature
}

public enum MacCommercialDeviceProofMessage {
    private static let domain = Data("SC-DEVICE-PROOF-v1".utf8)

    public static func make(
        challenge: MacCommercialDeviceProofChallenge,
        publicKeySEC1: Data
    ) throws -> Data {
        guard validIdentifier(challenge.audience, maximum: 128),
              validIdentifier(challenge.id, maximum: 128) else {
            throw MacCommercialDeviceProofError.identifier
        }
        guard challenge.nonce.count == 32,
              challenge.nonce.contains(where: { $0 != 0 }) else {
            throw MacCommercialDeviceProofError.nonce
        }
        guard challenge.expiresAtUnixSeconds > 0 else {
            throw MacCommercialDeviceProofError.time
        }
        guard publicKeySEC1.count == 65, publicKeySEC1.first == 0x04 else {
            throw MacCommercialDeviceProofError.publicKey
        }
        let audience = Data(challenge.audience.utf8)
        let challengeID = Data(challenge.id.utf8)
        guard let audienceLength = UInt16(exactly: audience.count),
              let challengeLength = UInt16(exactly: challengeID.count) else {
            throw MacCommercialDeviceProofError.identifier
        }
        var message = Data()
        message.reserveCapacity(
            domain.count + 2 + 2 + audience.count + 2 + challengeID.count + 32 + 8 + 65
        )
        message.append(domain)
        message.append(0)
        message.append(challenge.operation.rawValue)
        message.appendBigEndian(audienceLength)
        message.append(audience)
        message.appendBigEndian(challengeLength)
        message.append(challengeID)
        message.append(challenge.nonce)
        message.appendBigEndian(challenge.expiresAtUnixSeconds)
        message.append(publicKeySEC1)
        return message
    }

    private static func validIdentifier(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }
}

private extension Data {
    mutating func appendBigEndian<T: FixedWidthInteger>(_ value: T) {
        var encoded = value.bigEndian
        Swift.withUnsafeBytes(of: &encoded) { append(contentsOf: $0) }
    }
}
