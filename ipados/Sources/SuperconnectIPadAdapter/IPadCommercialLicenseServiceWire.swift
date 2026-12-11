import CoreFoundation
import Foundation

enum IPadCommercialLicenseOperation: String, Sendable {
    case enroll
    case refresh

    var proofOperation: IPadCommercialDeviceProofOperation {
        self == .enroll ? .enroll : .refresh
    }
}

enum IPadCommercialLicenseWireError: Error, Equatable {
    case input
    case contract
    case operation
    case audience
    case challenge
    case time
    case deviceBinding
    case grant
}

struct IPadCommercialEnrollmentReceipt: Equatable, Sendable {
    let deviceThumbprintSHA256: Data
    let changed: Bool
    let authenticatedServerTime: Date
}

struct IPadCommercialGrantResponse: Equatable, Sendable {
    var token: Data
    let authenticatedServerTime: Date
}

enum IPadCommercialLicenseServiceWire {
    private static let contract = "SC-LICENSE-HTTP-v1"
    private static let maximumChallengeBytes = 4_096
    private static let maximumResultBytes = 8_192
    private static let maximumChallengeLifetime: UInt64 = 5 * 60

    static func encodeChallengeRequest(
        operation: IPadCommercialLicenseOperation,
        audience: String
    ) throws -> Data {
        guard validIdentifier(audience, maximum: 128) else {
            throw IPadCommercialLicenseWireError.audience
        }
        return try encode(["operation": operation.rawValue, "audience": audience])
    }

    static func decodeChallenge(
        _ data: Data,
        expectedOperation: IPadCommercialLicenseOperation,
        expectedAudience: String
    ) throws -> IPadCommercialDeviceProofChallenge {
        let object = try exactObject(
            data,
            maximum: maximumChallengeBytes,
            keys: [
                "contract", "operation", "audience", "challengeId", "nonceBase64URL",
                "expiresAtUnixSeconds", "authenticatedServerTimeUnixSeconds",
            ]
        )
        guard string(object, "contract") == contract else {
            throw IPadCommercialLicenseWireError.contract
        }
        guard string(object, "operation") == expectedOperation.rawValue else {
            throw IPadCommercialLicenseWireError.operation
        }
        guard string(object, "audience") == expectedAudience,
              validIdentifier(expectedAudience, maximum: 128) else {
            throw IPadCommercialLicenseWireError.audience
        }
        guard let challengeID = string(object, "challengeId"),
              validIdentifier(challengeID, maximum: 128),
              let encodedNonce = string(object, "nonceBase64URL"),
              let nonce = canonicalBase64URL(encodedNonce, exactCount: 32),
              nonce.contains(where: { $0 != 0 }) else {
            throw IPadCommercialLicenseWireError.challenge
        }
        guard let expiresAt = unsignedInteger(object, "expiresAtUnixSeconds"),
              let serverTime = unsignedInteger(object, "authenticatedServerTimeUnixSeconds"),
              serverTime > 0, expiresAt > serverTime,
              expiresAt - serverTime <= maximumChallengeLifetime else {
            throw IPadCommercialLicenseWireError.time
        }
        return IPadCommercialDeviceProofChallenge(
            id: challengeID,
            operation: expectedOperation.proofOperation,
            audience: expectedAudience,
            nonce: nonce,
            expiresAtUnixSeconds: expiresAt
        )
    }

    static func encodeProofRequest(_ proof: IPadCommercialDeviceProofSubmission) throws -> Data {
        guard validIdentifier(proof.challengeID, maximum: 128),
              proof.publicKeySEC1.count == 65, proof.publicKeySEC1.first == 0x04,
              !proof.signatureDER.isEmpty, proof.signatureDER.count <= 80 else {
            throw IPadCommercialLicenseWireError.input
        }
        return try encode([
            "challengeId": proof.challengeID,
            "publicKeySEC1Base64URL": proof.publicKeySEC1.canonicalBase64URL,
            "signatureDERBase64URL": proof.signatureDER.canonicalBase64URL,
        ])
    }

    static func decodeEnrollment(_ data: Data) throws -> IPadCommercialEnrollmentReceipt {
        let object = try exactObject(
            data,
            maximum: maximumResultBytes,
            keys: [
                "contract", "deviceKeyThumbprintBase64URL", "changed",
                "authenticatedServerTimeUnixSeconds",
            ]
        )
        guard string(object, "contract") == contract else {
            throw IPadCommercialLicenseWireError.contract
        }
        guard let encoded = string(object, "deviceKeyThumbprintBase64URL"),
              let thumbprint = canonicalBase64URL(encoded, exactCount: 32),
              let changed = object["changed"] as? Bool else {
            throw IPadCommercialLicenseWireError.deviceBinding
        }
        return IPadCommercialEnrollmentReceipt(
            deviceThumbprintSHA256: thumbprint,
            changed: changed,
            authenticatedServerTime: try authenticatedServerTime(object)
        )
    }

    static func decodeGrant(_ data: Data) throws -> IPadCommercialGrantResponse {
        let object = try exactObject(
            data,
            maximum: maximumResultBytes,
            keys: ["contract", "token", "authenticatedServerTimeUnixSeconds"]
        )
        guard string(object, "contract") == contract,
              let compact = string(object, "token"),
              !compact.isEmpty, compact.utf8.count <= 4_096,
              compact.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace }),
              let token = compact.data(using: .utf8) else {
            throw IPadCommercialLicenseWireError.grant
        }
        return IPadCommercialGrantResponse(
            token: token,
            authenticatedServerTime: try authenticatedServerTime(object)
        )
    }

    private static func authenticatedServerTime(_ object: [String: Any]) throws -> Date {
        guard let value = unsignedInteger(object, "authenticatedServerTimeUnixSeconds"),
              value > 0 else { throw IPadCommercialLicenseWireError.time }
        return Date(timeIntervalSince1970: TimeInterval(value))
    }

    private static func exactObject(
        _ data: Data,
        maximum: Int,
        keys: [String]
    ) throws -> [String: Any] {
        guard let object = IPadCommercialStrictJSON.exactObject(
            data, maximumBytes: maximum, keys: Set(keys)
        ) else {
            throw IPadCommercialLicenseWireError.input
        }
        return object
    }

    private static func encode(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              data.count <= maximumChallengeBytes else {
            throw IPadCommercialLicenseWireError.input
        }
        return data
    }

    private static func string(_ object: [String: Any], _ key: String) -> String? {
        object[key] as? String
    }

    private static func validIdentifier(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }

    private static func unsignedInteger(_ object: [String: Any], _ key: String) -> UInt64? {
        guard let number = object[key] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !String(cString: number.objCType).contains("f"),
              !String(cString: number.objCType).contains("d"),
              number.int64Value >= 0 else { return nil }
        return number.uint64Value
    }

    private static func canonicalBase64URL(_ value: String, exactCount: Int) -> Data? {
        guard !value.isEmpty, !value.contains("="),
              value.utf8.allSatisfy({
                  ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122)
                      || ($0 >= 48 && $0 <= 57) || $0 == 45 || $0 == 95
              }) else { return nil }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        guard let decoded = Data(base64Encoded: standard), decoded.count == exactCount,
              decoded.canonicalBase64URL == value else { return nil }
        return decoded
    }

}

private extension Data {
    var canonicalBase64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
