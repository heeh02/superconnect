import Foundation

public enum MacCommercialConfigurationError: Error, Equatable {
    case missing
    case malformed
    case untrusted
}

public struct MacCommercialVerificationKey: Decodable, Equatable, Sendable {
    public let kid: String
    public let publicKeySEC1: Data

    private enum CodingKeys: String, CodingKey {
        case kid
        case publicKeySEC1Base64URL
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kid = try values.decode(String.self, forKey: .kid)
        let encoded = try values.decode(String.self, forKey: .publicKeySEC1Base64URL)
        guard Self.validIdentifier(kid, maximum: 128),
              let decoded = Data(base64URLEncoded: encoded),
              decoded.count == 65,
              decoded.first == 0x04 else {
            throw MacCommercialConfigurationError.malformed
        }
        publicKeySEC1 = decoded
    }

    private static func validIdentifier(_ value: String, maximum: Int) -> Bool {
        !value.isEmpty && value.utf8.count <= maximum && !value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0)
        }
    }
}

public struct MacCommercialLicenseConfiguration: Decodable, Equatable, Sendable {
    private static let selectedProductionIssuer = "https://commercial.geminihe.org"
    private static let selectedProductionVerifierBridge =
        "https://commercial.geminihe.org/v1/tenants/superconnect/grants/refresh"

    public enum Environment: String, Decodable, Sendable {
        case unconfigured = "UNCONFIGURED"
        case staging = "STAGING"
        case production = "PRODUCTION"
    }

    public let environment: Environment
    public let issuer: String?
    public let audience: String
    public let refreshURL: URL?
    public let checkoutURL: URL?
    public let serviceEndpoints: MacCommercialLicenseServiceEndpoints?
    public let verificationKeys: [MacCommercialVerificationKey]

    private let contract: String
    private enum CodingKeys: String, CodingKey {
        case contract, environment, issuer, audience, refreshURL = "refreshUrl"
        case checkoutURL = "checkoutUrl"
        case verificationKeys
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        contract = try values.decode(String.self, forKey: .contract)
        environment = try values.decode(Environment.self, forKey: .environment)
        issuer = try values.decodeIfPresent(String.self, forKey: .issuer)
        audience = try values.decode(String.self, forKey: .audience)
        refreshURL = try values.decodeIfPresent(URL.self, forKey: .refreshURL)
        checkoutURL = try values.decodeIfPresent(URL.self, forKey: .checkoutURL)
        verificationKeys = try values.decode([MacCommercialVerificationKey].self, forKey: .verificationKeys)
        guard contract == "superconnect.mac-commercial-license-config.v1",
              audience == "com.superconnect.mac",
              Set(verificationKeys.map(\.kid)).count == verificationKeys.count else {
            throw MacCommercialConfigurationError.malformed
        }
        switch environment {
        case .unconfigured:
            guard issuer == nil, refreshURL == nil, checkoutURL == nil, verificationKeys.isEmpty else {
                throw MacCommercialConfigurationError.malformed
            }
            serviceEndpoints = nil
        case .staging:
            guard let issuer, Self.validHTTPS(issuer),
                  let refreshURL,
                  !verificationKeys.isEmpty else {
                throw MacCommercialConfigurationError.malformed
            }
            if let checkoutURL, !Self.validHTTPS(checkoutURL.absoluteString) {
                throw MacCommercialConfigurationError.malformed
            }
            do {
                serviceEndpoints = try MacCommercialLicenseServiceEndpoints(
                    refreshURL: refreshURL)
            } catch {
                throw MacCommercialConfigurationError.malformed
            }
        case .production:
            guard issuer == Self.selectedProductionIssuer,
                  refreshURL?.absoluteString == Self.selectedProductionVerifierBridge,
                  checkoutURL == nil,
                  !verificationKeys.isEmpty else {
                throw MacCommercialConfigurationError.untrusted
            }
            // The selected Direct SDK owns all production networking through
            // POST /v1/runtime/sessions. Keep only the tenant-scoped URL as local verifier
            // authority; never construct the retired native email/grant HTTP transport.
            serviceEndpoints = nil
        }
    }

    public func key(id: String) -> Data? {
        verificationKeys.first { $0.kid == id }?.publicKeySEC1
    }

    public static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(forResource: "commercial-license-config", withExtension: "json") else {
            throw MacCommercialConfigurationError.missing
        }
        do {
            return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
        } catch let error as MacCommercialConfigurationError {
            throw error
        } catch {
            throw MacCommercialConfigurationError.malformed
        }
    }

    private static func validHTTPS(_ value: String) -> Bool {
        guard let components = URLComponents(string: value),
              components.scheme == "https",
              let host = components.host,
              !host.isEmpty,
              components.user == nil,
              components.password == nil,
              components.fragment == nil else { return false }
        return true
    }
}

private extension Data {
    init?(base64URLEncoded value: String) {
        guard !value.isEmpty, !value.contains("=") else { return nil }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        self.init(base64Encoded: standard, options: [])
    }
}
