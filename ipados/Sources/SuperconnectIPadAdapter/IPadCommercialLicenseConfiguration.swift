import Foundation

enum IPadCommercialConfigurationError: Error {
    case missing
    case malformed
}

struct IPadCommercialLicenseConfiguration: Decodable {
    enum Environment: String, Decodable {
        case unconfigured = "UNCONFIGURED"
        case staging = "STAGING"
        case production = "PRODUCTION"
    }

    struct VerificationKey: Decodable {
        let kid: String
        let publicKeySEC1Base64URL: String

        var bytes: Data? {
            Data(base64URLSegment: publicKeySEC1Base64URL, allowPadding: false)
        }
    }

    let contract: String
    let environment: Environment
    let issuer: String?
    let audience: String
    let grantExchangeURL: URL?
    let storeVerificationURL: URL?
    let supporterProductID: String
    let allDeviceProductID: String
    let verificationKeys: [VerificationKey]
    let emailCodeURL: URL?
    let emailSessionURL: URL?

    private enum CodingKeys: String, CodingKey {
        case contract, environment, issuer, audience, verificationKeys
        case grantExchangeURL = "grantExchangeUrl"
        case storeVerificationURL = "storeVerificationUrl"
        case supporterProductID = "supporterProductId"
        case allDeviceProductID = "allDeviceProductId"
        case emailCodeURL = "emailCodeUrl"
        case emailSessionURL = "emailSessionUrl"
    }

    init(
        contract: String,
        environment: Environment,
        issuer: String?,
        audience: String,
        grantExchangeURL: URL?,
        storeVerificationURL: URL?,
        supporterProductID: String,
        allDeviceProductID: String,
        verificationKeys: [VerificationKey],
        emailCodeURL: URL? = nil,
        emailSessionURL: URL? = nil
    ) {
        self.contract = contract
        self.environment = environment
        self.issuer = issuer
        self.audience = audience
        self.grantExchangeURL = grantExchangeURL
        self.storeVerificationURL = storeVerificationURL
        self.supporterProductID = supporterProductID
        self.allDeviceProductID = allDeviceProductID
        self.verificationKeys = verificationKeys
        self.emailCodeURL = emailCodeURL
        self.emailSessionURL = emailSessionURL
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        contract = try container.decode(String.self, forKey: .contract)
        environment = try container.decode(Environment.self, forKey: .environment)
        issuer = try container.decodeIfPresent(String.self, forKey: .issuer)
        audience = try container.decode(String.self, forKey: .audience)
        grantExchangeURL = try container.decodeIfPresent(URL.self, forKey: .grantExchangeURL)
        storeVerificationURL = try container.decodeIfPresent(URL.self, forKey: .storeVerificationURL)
        supporterProductID = try container.decode(String.self, forKey: .supporterProductID)
        allDeviceProductID = try container.decode(String.self, forKey: .allDeviceProductID)
        verificationKeys = try container.decode([VerificationKey].self, forKey: .verificationKeys)
        emailCodeURL = try container.decodeIfPresent(URL.self, forKey: .emailCodeURL)
        emailSessionURL = try container.decodeIfPresent(URL.self, forKey: .emailSessionURL)
    }

    static func load(bundle: Bundle = .main) throws -> Self {
        guard let url = bundle.url(
            forResource: "commercial-license-config", withExtension: "json"
        ) else { throw IPadCommercialConfigurationError.missing }
        let value: Self
        do { value = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
        catch { throw IPadCommercialConfigurationError.malformed }
        guard value.contract == "superconnect.ipados-commercial-license-config.v1",
              value.audience == "com.superconnect.ipad",
              value.supporterProductID == "com.superconnect.commercial.supporter6.v1",
              value.allDeviceProductID == "com.superconnect.commercial.all-device66.v1",
              Set(value.verificationKeys.map(\.kid)).count == value.verificationKeys.count,
              value.verificationKeys.allSatisfy({
                  !$0.kid.isEmpty && $0.kid.utf8.count <= 128 && $0.bytes?.count == 65
              }),
              (value.emailCodeURL == nil) == (value.emailSessionURL == nil),
              Self.validEmailActivationURLs(
                  codeURL: value.emailCodeURL, sessionURL: value.emailSessionURL
              ) else { throw IPadCommercialConfigurationError.malformed }
        switch value.environment {
        case .unconfigured:
            guard value.issuer == nil,
                  value.grantExchangeURL == nil,
                  value.storeVerificationURL == nil,
                  value.emailCodeURL == nil,
                  value.emailSessionURL == nil,
                  value.verificationKeys.isEmpty else {
                throw IPadCommercialConfigurationError.malformed
            }
        case .staging, .production:
            guard let issuer = value.issuer,
                  issuer.hasPrefix("https://"),
                  let exchange = value.grantExchangeURL,
                  (try? IPadCommercialLicenseServiceEndpoints(refreshURL: exchange)) != nil,
                  let store = value.storeVerificationURL,
                  (try? IPadStoreReferenceEndpoint(url: store)) != nil,
                  exchange.scheme == store.scheme,
                  exchange.host == store.host,
                  exchange.port == store.port,
                  !value.verificationKeys.isEmpty else {
                throw IPadCommercialConfigurationError.malformed
            }
            if value.environment == .production,
               issuer.contains("example") || exchange.host?.contains("example") == true
                   || store.host?.contains("example") == true {
                throw IPadCommercialConfigurationError.malformed
            }
        }
        return value
    }

    func key(id: String) -> Data? {
        verificationKeys.first { $0.kid == id }?.bytes
    }

    private static func validEmailActivationURLs(codeURL: URL?, sessionURL: URL?) -> Bool {
        guard let codeURL, let sessionURL,
              let code = URLComponents(url: codeURL, resolvingAgainstBaseURL: false),
              let session = URLComponents(url: sessionURL, resolvingAgainstBaseURL: false) else {
            return codeURL == nil && sessionURL == nil
        }
        func valid(_ components: URLComponents, path: String) -> Bool {
            components.scheme == "https"
                && components.host?.isEmpty == false
                && components.user == nil
                && components.password == nil
                && components.query == nil
                && components.fragment == nil
                && components.path == path
        }
        return valid(code, path: "/v1/account/email/code")
            && valid(session, path: "/v1/account/email/session")
            && code.scheme == session.scheme
            && code.host == session.host
            && code.port == session.port
    }
}

private extension Data {
    init?(base64URLSegment value: String, allowPadding: Bool) {
        guard !value.isEmpty, allowPadding || !value.contains("=") else { return nil }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        self.init(base64Encoded: standard, options: [])
    }
}
