import Foundation

public enum MacCommercialEmailActivationError: Error, Equatable {
    case invalidEmail
    case invalidCode
    case invalidResponse
    case sessionExpired
    case sessionUnavailable
    case paymentUnverified
}

public struct MacCommercialEmailCodeResponse: Equatable, Sendable {
    public let requestID: String
    public let expiresAtUnixSeconds: UInt64
    public let resendAfterUnixSeconds: UInt64

    public init(
        requestID: String,
        expiresAtUnixSeconds: UInt64,
        resendAfterUnixSeconds: UInt64
    ) {
        self.requestID = requestID
        self.expiresAtUnixSeconds = expiresAtUnixSeconds
        self.resendAfterUnixSeconds = resendAfterUnixSeconds
    }
}

public struct MacCommercialEmailSessionResponse: Codable, Equatable, Sendable {
    public let sessionToken: String
    public let expiresAtUnixSeconds: UInt64

    public init(sessionToken: String, expiresAtUnixSeconds: UInt64) {
        self.sessionToken = sessionToken
        self.expiresAtUnixSeconds = expiresAtUnixSeconds
    }
}

public enum MacCommercialEmailServiceWire {
    private static let contract = "SC-EMAIL-ACTIVATION-v1"
    private static let maximumRequestBytes = 1_024
    private static let maximumResponseBytes = 4_096

    public static func encodeCodeRequest(email: String) throws -> Data {
        guard validEmail(email) else {
            throw MacCommercialEmailActivationError.invalidEmail
        }
        return try encode(["email": email])
    }

    public static func isValidEmail(_ value: String) -> Bool {
        validEmail(value)
    }

    public static func decodeCodeResponse(_ data: Data) throws -> MacCommercialEmailCodeResponse {
        let object = try exactObject(
            data,
            keys: [
                "contract", "requestId", "expiresAtUnixSeconds", "resendAfterUnixSeconds",
            ]
        )
        guard string(object, "contract") == contract,
              let requestID = string(object, "requestId"),
              validRequestID(requestID),
              let expires = unsignedInteger(object, "expiresAtUnixSeconds"),
              let resendAfter = unsignedInteger(object, "resendAfterUnixSeconds"),
              expires > resendAfter,
              resendAfter > 0 else {
            throw MacCommercialEmailActivationError.invalidResponse
        }
        return MacCommercialEmailCodeResponse(
            requestID: requestID,
            expiresAtUnixSeconds: expires,
            resendAfterUnixSeconds: resendAfter
        )
    }

    public static func encodeSessionRequest(requestID: String, code: String) throws -> Data {
        guard validRequestID(requestID) else {
            throw MacCommercialEmailActivationError.invalidResponse
        }
        guard code.utf8.count == 6,
              code.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            throw MacCommercialEmailActivationError.invalidCode
        }
        return try encode(["requestId": requestID, "code": code])
    }

    public static func decodeSessionResponse(_ data: Data) throws -> MacCommercialEmailSessionResponse {
        let object = try exactObject(
            data,
            keys: ["contract", "sessionToken", "expiresAtUnixSeconds"]
        )
        guard string(object, "contract") == contract,
              let token = string(object, "sessionToken"),
              isValidSessionToken(token),
              let expires = unsignedInteger(object, "expiresAtUnixSeconds"),
              expires > 0 else {
            throw MacCommercialEmailActivationError.invalidResponse
        }
        return MacCommercialEmailSessionResponse(
            sessionToken: token,
            expiresAtUnixSeconds: expires
        )
    }

    private static func encode(_ object: [String: String]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              data.count <= maximumRequestBytes else {
            throw MacCommercialEmailActivationError.invalidResponse
        }
        return data
    }

    private static func exactObject(_ data: Data, keys: [String]) throws -> [String: Any] {
        guard !data.isEmpty,
              data.count <= maximumResponseBytes,
              let occurrences = topLevelKeyOccurrences(data),
              occurrences.count == keys.count,
              keys.allSatisfy({ occurrences[$0] == 1 }),
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys) == Set(keys) else {
            throw MacCommercialEmailActivationError.invalidResponse
        }
        return object
    }

    private static func validEmail(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty,
              bytes.count <= 254,
              bytes.allSatisfy({ $0 <= 0x7F }),
              !bytes.contains(where: isASCIIWhitespace) else { return false }

        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2 else { return false }
        let local = Array(parts[0].utf8)
        let domain = Array(parts[1].utf8)
        guard !local.isEmpty,
              local.count <= 64,
              !domain.isEmpty,
              local.first != 0x2E,
              local.last != 0x2E,
              !parts[0].contains(".."),
              local.allSatisfy(validLocalByte) else { return false }

        let labels = parts[1].split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        return labels.allSatisfy { label in
            let labelBytes = Array(label.utf8)
            return !labelBytes.isEmpty
                && labelBytes.count <= 63
                && labelBytes.first != 0x2D
                && labelBytes.last != 0x2D
                && labelBytes.allSatisfy {
                    ($0 >= 0x30 && $0 <= 0x39)
                        || ($0 >= 0x41 && $0 <= 0x5A)
                        || ($0 >= 0x61 && $0 <= 0x7A)
                        || $0 == 0x2D
                }
        }
    }

    private static func validLocalByte(_ byte: UInt8) -> Bool {
        (byte >= 0x30 && byte <= 0x39)
            || (byte >= 0x41 && byte <= 0x5A)
            || (byte >= 0x61 && byte <= 0x7A)
            || [0x2E, 0x21, 0x23, 0x24, 0x25, 0x26, 0x27, 0x2A, 0x2B, 0x2D,
                0x2F, 0x3D, 0x3F, 0x5E, 0x5F, 0x60, 0x7B, 0x7C, 0x7D, 0x7E].contains(byte)
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x09 || byte == 0x0A || byte == 0x0B || byte == 0x0C
            || byte == 0x0D || byte == 0x20
    }

    private static func validRequestID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard value.hasPrefix("em_"), !bytes.isEmpty, bytes.count <= 64 else { return false }
        return bytes.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39)
                || ($0 >= 0x41 && $0 <= 0x5A)
                || ($0 >= 0x61 && $0 <= 0x7A)
                || $0 == 0x5F
                || $0 == 0x2D
        }
    }

    static func isValidSessionToken(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        return !bytes.isEmpty
            && bytes.count <= 2_048
            && bytes.allSatisfy { $0 >= 0x21 && $0 <= 0x7E }
    }

    private static func string(_ object: [String: Any], _ key: String) -> String? {
        object[key] as? String
    }

    private static func unsignedInteger(_ object: [String: Any], _ key: String) -> UInt64? {
        guard let number = object[key] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !String(cString: number.objCType).contains("f"),
              !String(cString: number.objCType).contains("d"),
              number.int64Value >= 0 else { return nil }
        return number.uint64Value
    }

    // Foundation's JSON dictionary silently keeps the last duplicate key. Scan the top-level
    // object first so duplicate and escaped keys cannot become an accepted session.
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
