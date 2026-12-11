import Foundation

enum IPadCommercialDeviceProofOperation: UInt8, Sendable {
    case enroll = 1
    case refresh = 2
}

struct IPadCommercialDeviceProofChallenge: Equatable, Sendable {
    let id: String
    let operation: IPadCommercialDeviceProofOperation
    let audience: String
    let nonce: Data
    let expiresAtUnixSeconds: UInt64
}

struct IPadCommercialDeviceProofSubmission: Equatable, Sendable {
    let challengeID: String
    let publicKeySEC1: Data
    let signatureDER: Data
}

enum IPadCommercialDeviceProofError: Error, Equatable {
    case unconfigured
    case identifier
    case audience
    case nonce
    case time
    case publicKey
    case signature
}

enum IPadCommercialDeviceProofMessage {
    private static let domain = Data("SC-DEVICE-PROOF-v1".utf8)

    static func make(
        challenge: IPadCommercialDeviceProofChallenge,
        publicKeySEC1: Data
    ) throws -> Data {
        guard validIdentifier(challenge.audience, maximum: 128),
              validIdentifier(challenge.id, maximum: 128) else {
            throw IPadCommercialDeviceProofError.identifier
        }
        guard challenge.nonce.count == 32,
              challenge.nonce.contains(where: { $0 != 0 }) else {
            throw IPadCommercialDeviceProofError.nonce
        }
        guard challenge.expiresAtUnixSeconds > 0 else {
            throw IPadCommercialDeviceProofError.time
        }
        guard publicKeySEC1.count == 65, publicKeySEC1.first == 0x04 else {
            throw IPadCommercialDeviceProofError.publicKey
        }
        let audience = Data(challenge.audience.utf8)
        let challengeID = Data(challenge.id.utf8)
        guard let audienceLength = UInt16(exactly: audience.count),
              let challengeLength = UInt16(exactly: challengeID.count) else {
            throw IPadCommercialDeviceProofError.identifier
        }
        var message = Data()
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
