import Foundation

public enum MacCommercialLicenseOperation: String, Sendable {
    case enroll
    case refresh

    fileprivate var proofOperation: MacCommercialDeviceProofOperation {
        switch self {
        case .enroll: .enroll
        case .refresh: .refresh
        }
    }
}

public enum MacCommercialLicenseServiceWireError: Error, Equatable {
    case input
    case contract
    case operation
    case audience
    case challenge
    case time
    case deviceBinding
    case grant
    case payment
}

public struct MacCommercialEnrollmentReceipt: Equatable, Sendable {
    public let deviceThumbprintSHA256: Data
    public let changed: Bool
    public let authenticatedServerTime: Date

    public init(
        deviceThumbprintSHA256: Data,
        changed: Bool,
        authenticatedServerTime: Date
    ) {
        self.deviceThumbprintSHA256 = deviceThumbprintSHA256
        self.changed = changed
        self.authenticatedServerTime = authenticatedServerTime
    }
}

struct MacCommercialGrantResponse: Equatable, Sendable {
    let token: Data
    let authenticatedServerTime: Date
}

public enum MacCommercialLicenseServiceWire {
    private static let contract = "SC-LICENSE-HTTP-v1"
    private static let maximumChallengeBytes = 4_096
    private static let maximumResultBytes = 8_192
    private static let maximumChallengeLifetime: UInt64 = 5 * 60

    public static func encodeChallengeRequest(
        operation: MacCommercialLicenseOperation,
        audience: String
    ) throws -> Data {
        guard validIdentifier(audience, maximum: 128) else {
            throw MacCommercialLicenseServiceWireError.audience
        }
        return try encode([
            "operation": operation.rawValue,
            "audience": audience,
        ])
    }

    public static func decodeChallenge(
        _ data: Data,
        expectedOperation: MacCommercialLicenseOperation,
        expectedAudience: String
    ) throws -> MacCommercialDeviceProofChallenge {
        let keys = [
            "contract", "operation", "audience", "challengeId", "nonceBase64URL",
            "expiresAtUnixSeconds", "authenticatedServerTimeUnixSeconds",
        ]
        let object = try exactObject(data, maximum: maximumChallengeBytes, keys: keys)
        guard string(object, "contract") == contract else {
            throw MacCommercialLicenseServiceWireError.contract
        }
        guard string(object, "operation") == expectedOperation.rawValue else {
            throw MacCommercialLicenseServiceWireError.operation
        }
        guard string(object, "audience") == expectedAudience,
              validIdentifier(expectedAudience, maximum: 128) else {
            throw MacCommercialLicenseServiceWireError.audience
        }
        guard let challengeID = string(object, "challengeId"),
              validIdentifier(challengeID, maximum: 128),
              let encodedNonce = string(object, "nonceBase64URL"),
              let nonce = canonicalBase64URL(encodedNonce, exactCount: 32),
              nonce.contains(where: { $0 != 0 }) else {
            throw MacCommercialLicenseServiceWireError.challenge
        }
        guard let expiresAt = unsignedInteger(object, "expiresAtUnixSeconds"),
              let serverTime = unsignedInteger(
                object, "authenticatedServerTimeUnixSeconds"),
              serverTime > 0,
              expiresAt > serverTime,
              expiresAt - serverTime <= maximumChallengeLifetime else {
            throw MacCommercialLicenseServiceWireError.time
        }
        return MacCommercialDeviceProofChallenge(
            id: challengeID,
            operation: expectedOperation.proofOperation,
            audience: expectedAudience,
            nonce: nonce,
            expiresAtUnixSeconds: expiresAt
        )
    }

    public static func encodeProofRequest(
        _ proof: MacCommercialDeviceProofSubmission
    ) throws -> Data {
        guard validIdentifier(proof.challengeID, maximum: 128),
              proof.publicKeySEC1.count == 65,
              proof.publicKeySEC1.first == 0x04,
              !proof.signatureDER.isEmpty,
              proof.signatureDER.count <= 80 else {
            throw MacCommercialLicenseServiceWireError.input
        }
        return try encode([
            "challengeId": proof.challengeID,
            "publicKeySEC1Base64URL": proof.publicKeySEC1.canonicalBase64URL,
            "signatureDERBase64URL": proof.signatureDER.canonicalBase64URL,
        ])
    }

    /// Encodes the provider transaction reference for the existing direct-checkout route.
    ///
    /// The service DTO retains its historical `checkoutSessionId` field name; the value is the
    /// Paddle `transactionId` returned by the browser and is verified server-side before it can
    /// affect the account ledger.
    public static func encodeStoreVerification(transactionID: String) throws -> Data {
        guard validIdentifier(transactionID, maximum: 256) else {
            throw MacCommercialLicenseServiceWireError.payment
        }
        return try encode([
            "storefront": "approved-direct-checkout",
            "checkoutSessionId": transactionID,
        ])
    }

    /// Source-compatible spelling for callers that still refer to the service DTO field. New
    /// checkout callback code should use `transactionID` so the provider reference cannot be
    /// confused with a locally-created checkout session.
    public static func encodeStoreVerification(checkoutSessionID: String) throws -> Data {
        try encodeStoreVerification(transactionID: checkoutSessionID)
    }

    public static func decodeStoreVerification(
        _ data: Data
    ) throws -> MacCommercialStoreVerificationReceipt {
        let object = try exactObject(
            data,
            maximum: maximumResultBytes,
            keys: [
                "contract", "verified", "changed", "authenticatedServerTimeUnixSeconds",
            ]
        )
        guard string(object, "contract") == contract,
              let verified = object["verified"] as? Bool,
              let changed = object["changed"] as? Bool else {
            throw MacCommercialLicenseServiceWireError.payment
        }
        return MacCommercialStoreVerificationReceipt(
            verified: verified,
            changed: changed,
            authenticatedServerTime: try authenticatedServerTime(object)
        )
    }

    public static func decodeEnrollment(_ data: Data) throws -> MacCommercialEnrollmentReceipt {
        let object = try exactObject(
            data,
            maximum: maximumResultBytes,
            keys: [
                "contract", "deviceKeyThumbprintBase64URL", "changed",
                "authenticatedServerTimeUnixSeconds",
            ]
        )
        guard string(object, "contract") == contract else {
            throw MacCommercialLicenseServiceWireError.contract
        }
        guard let encoded = string(object, "deviceKeyThumbprintBase64URL"),
              let thumbprint = canonicalBase64URL(encoded, exactCount: 32),
              let changed = object["changed"] as? Bool else {
            throw MacCommercialLicenseServiceWireError.deviceBinding
        }
        return MacCommercialEnrollmentReceipt(
            deviceThumbprintSHA256: thumbprint,
            changed: changed,
            authenticatedServerTime: try authenticatedServerTime(object)
        )
    }

    static func decodeGrant(_ data: Data) throws -> MacCommercialGrantResponse {
        let object = try exactObject(
            data,
            maximum: maximumResultBytes,
            keys: ["contract", "token", "authenticatedServerTimeUnixSeconds"]
        )
        guard string(object, "contract") == contract else {
            throw MacCommercialLicenseServiceWireError.contract
        }
        guard let compact = string(object, "token"),
              !compact.isEmpty,
              compact.utf8.count <= 4_096,
              compact.unicodeScalars.allSatisfy({ !$0.properties.isWhitespace }),
              let token = compact.data(using: .utf8) else {
            throw MacCommercialLicenseServiceWireError.grant
        }
        return MacCommercialGrantResponse(
            token: token,
            authenticatedServerTime: try authenticatedServerTime(object)
        )
    }

    private static func authenticatedServerTime(_ object: [String: Any]) throws -> Date {
        guard let value = unsignedInteger(
            object, "authenticatedServerTimeUnixSeconds"), value > 0 else {
            throw MacCommercialLicenseServiceWireError.time
        }
        return Date(timeIntervalSince1970: TimeInterval(value))
    }

    private static func exactObject(
        _ data: Data,
        maximum: Int,
        keys: [String]
    ) throws -> [String: Any] {
        guard !data.isEmpty, data.count <= maximum,
              let occurrences = topLevelKeyOccurrences(data),
              occurrences.count == keys.count,
              keys.allSatisfy({ occurrences[$0] == 1 }),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == Set(keys) else {
            throw MacCommercialLicenseServiceWireError.input
        }
        return object
    }

    private static func encode(_ object: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(
                withJSONObject: object, options: [.sortedKeys]),
              data.count <= maximumChallengeBytes else {
            throw MacCommercialLicenseServiceWireError.input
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

    private static func unsignedInteger(
        _ object: [String: Any], _ key: String
    ) -> UInt64? {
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
        guard let decoded = Data(base64Encoded: standard),
              decoded.count == exactCount,
              decoded.canonicalBase64URL == value else { return nil }
        return decoded
    }

    // The service contract is deliberately flat. This scan rejects duplicate and escaped keys
    // before Foundation normalizes them into a dictionary.
    private static func topLevelKeyOccurrences(_ data: Data) -> [String: Int]? {
        let bytes = [UInt8](data)
        var index = 0
        func skipWhitespace() {
            while index < bytes.count, [9, 10, 13, 32].contains(bytes[index]) { index += 1 }
        }
        func parseString() -> String? {
            guard index < bytes.count, bytes[index] == 34 else { return nil }
            index += 1
            let start = index
            while index < bytes.count {
                if bytes[index] == 92 { return nil }
                if bytes[index] == 34 {
                    let value = String(bytes: bytes[start..<index], encoding: .utf8)
                    index += 1
                    return value
                }
                guard bytes[index] >= 32 else { return nil }
                index += 1
            }
            return nil
        }
        func skipValue() -> Bool {
            skipWhitespace()
            guard index < bytes.count else { return false }
            if bytes[index] == 34 { return parseString() != nil }
            let start = index
            while index < bytes.count, bytes[index] != 44, bytes[index] != 125 {
                guard bytes[index] != 123, bytes[index] != 91 else { return false }
                index += 1
            }
            return index > start
        }

        skipWhitespace()
        guard index < bytes.count, bytes[index] == 123 else { return nil }
        index += 1
        var occurrences = [String: Int]()
        while true {
            skipWhitespace()
            if index < bytes.count, bytes[index] == 125 {
                index += 1
                break
            }
            guard let key = parseString() else { return nil }
            occurrences[key, default: 0] += 1
            skipWhitespace()
            guard index < bytes.count, bytes[index] == 58 else { return nil }
            index += 1
            guard skipValue() else { return nil }
            skipWhitespace()
            guard index < bytes.count else { return nil }
            if bytes[index] == 44 {
                index += 1
                continue
            }
            if bytes[index] == 125 {
                index += 1
                break
            }
            return nil
        }
        skipWhitespace()
        return index == bytes.count ? occurrences : nil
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
