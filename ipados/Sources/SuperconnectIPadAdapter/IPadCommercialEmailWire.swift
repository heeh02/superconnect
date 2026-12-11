import CoreFoundation
import Foundation

enum IPadEmailActivationError: Error, Equatable {
    case endpoint
    case input
    case invalidEmail
    case invalidCode
    case invalidRequestID
    case invalidSessionToken
    case redirect
    case status(Int)
    case contentType
    case responseSize
    case response
    case sessionExpired
    case authenticationMutation
}

struct IPadEmailActivationEndpoints: Equatable, Sendable {
    let codeURL: URL
    let sessionURL: URL

    init(codeURL: URL, sessionURL: URL) throws {
        guard Self.isExactEndpoint(codeURL, path: "/v1/account/email/code"),
              Self.isExactEndpoint(sessionURL, path: "/v1/account/email/session"),
              let code = URLComponents(url: codeURL, resolvingAgainstBaseURL: false),
              let session = URLComponents(url: sessionURL, resolvingAgainstBaseURL: false),
              code.scheme == session.scheme,
              code.host == session.host,
              code.port == session.port else {
            throw IPadEmailActivationError.endpoint
        }
        self.codeURL = codeURL
        self.sessionURL = sessionURL
    }

    private static func isExactEndpoint(_ url: URL, path: String) -> Bool {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return false
        }
        return components.scheme == "https"
            && components.host?.isEmpty == false
            && components.user == nil
            && components.password == nil
            && components.query == nil
            && components.fragment == nil
            && components.path == path
    }
}

struct IPadEmailCodeIssuedResponse: Equatable, Sendable {
    let requestID: String
    let expiresAtUnixSeconds: UInt64
    let resendAfterUnixSeconds: UInt64
}

struct IPadEmailAccountSessionResponse: Equatable, Sendable {
    var sessionToken: Data
    let expiresAtUnixSeconds: UInt64
}

enum IPadEmailActivationWire {
    private static let contract = "SC-EMAIL-ACTIVATION-v1"

    static func encodeCodeRequest(email: String) throws -> Data {
        guard validEmailInput(email) else { throw IPadEmailActivationError.invalidEmail }
        return try encode(["email": email])
    }

    static func encodeSessionRequest(requestID: String, code: String) throws -> Data {
        guard validRequestID(requestID),
              code.utf8.count == 6,
              code.utf8.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            throw IPadEmailActivationError.input
        }
        return try encode(["requestId": requestID, "code": code])
    }

    static func decodeCodeResponse(_ data: Data) throws -> IPadEmailCodeIssuedResponse {
        guard let object = exactObject(
            data, keys: [
                "contract", "requestId", "expiresAtUnixSeconds", "resendAfterUnixSeconds",
            ]
        ),
              object["contract"] as? String == contract,
              let requestID = object["requestId"] as? String,
              validRequestID(requestID),
              let expires = unsignedInteger(object["expiresAtUnixSeconds"]),
              let resendAfter = unsignedInteger(object["resendAfterUnixSeconds"]),
              expires > 0, resendAfter > 0, expires > resendAfter else {
            throw IPadEmailActivationError.response
        }
        return IPadEmailCodeIssuedResponse(
            requestID: requestID,
            expiresAtUnixSeconds: expires,
            resendAfterUnixSeconds: resendAfter
        )
    }

    static func decodeSessionResponse(_ data: Data) throws -> IPadEmailAccountSessionResponse {
        guard let object = exactObject(
            data, keys: ["contract", "sessionToken", "expiresAtUnixSeconds"]
        ),
              object["contract"] as? String == contract,
              let token = object["sessionToken"] as? String,
              validSessionToken(Data(token.utf8)),
              let expires = unsignedInteger(object["expiresAtUnixSeconds"]),
              expires > 0 else {
            throw IPadEmailActivationError.response
        }
        return IPadEmailAccountSessionResponse(
            sessionToken: Data(token.utf8), expiresAtUnixSeconds: expires
        )
    }

    static func validEmailInput(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 768
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    static func validRequestID(_ value: String) -> Bool {
        !value.isEmpty
            && value.utf8.count <= 256
            && !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    static func validSessionToken(_ value: Data) -> Bool {
        guard let string = String(data: value, encoding: .utf8),
              !string.isEmpty, string.utf8.count <= 768 else { return false }
        return string.unicodeScalars.allSatisfy {
            !CharacterSet.controlCharacters.contains($0) && !$0.properties.isWhitespace
        }
    }

    private static func encode(_ object: [String: String]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              data.count <= 1_024 else {
            throw IPadEmailActivationError.input
        }
        return data
    }

    private static func exactObject(_ data: Data, keys: Set<String>) -> [String: Any]? {
        IPadCommercialStrictJSON.exactObject(data, maximumBytes: 1_024, keys: keys)
    }

    private static func unsignedInteger(_ value: Any?) -> UInt64? {
        guard let number = value as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID(),
              !String(cString: number.objCType).contains("f"),
              !String(cString: number.objCType).contains("d"),
              number.int64Value >= 0,
              number.doubleValue == Double(number.uint64Value) else { return nil }
        return number.uint64Value
    }
}
