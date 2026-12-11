import Foundation

public enum MacCommercialLicenseHTTPError: Error, Equatable {
    case endpoint
    case input
    case authenticationMutation
    case status(Int)
    case contentType
    case redirect
    case responseSize
    case response
}

public struct MacCommercialLicenseServiceEndpoints: Equatable, Sendable {
    public let challengeURL: URL
    public let enrollmentURL: URL
    public let refreshURL: URL
    public let storeVerifyURL: URL
    public let emailCodeURL: URL
    public let emailSessionURL: URL
    public let accountDeleteURL: URL

    public init(refreshURL: URL) throws {
        guard var components = URLComponents(url: refreshURL, resolvingAgainstBaseURL: false),
              components.scheme == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path == "/v1/grants/refresh" else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.refreshURL = refreshURL
        components.path = "/v1/device/challenge"
        guard let challengeURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.challengeURL = challengeURL
        components.path = "/v1/device/enroll"
        guard let enrollmentURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.enrollmentURL = enrollmentURL
        components.path = "/v1/store/verify"
        guard let storeVerifyURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.storeVerifyURL = storeVerifyURL
        components.path = "/v1/account/email/code"
        guard let emailCodeURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.emailCodeURL = emailCodeURL
        components.path = "/v1/account/email/session"
        guard let emailSessionURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.emailSessionURL = emailSessionURL
        components.path = "/v1/account/delete"
        guard let accountDeleteURL = components.url else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.accountDeleteURL = accountDeleteURL
    }
}

@MainActor
public protocol MacCommercialRequestAuthorizing: AnyObject {
    /// Adds the external account-session authentication facts without changing protected facts.
    func authorize(_ request: URLRequest) async throws -> URLRequest
}

@MainActor
public protocol MacCommercialHTTPPerforming: AnyObject {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

@MainActor
public final class MacCommercialURLSessionHTTPClient: MacCommercialHTTPPerforming {
    private let session: URLSession

    public convenience init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        self.init(session: URLSession(
            configuration: configuration,
            delegate: MacCommercialRedirectRejectingDelegate(),
            delegateQueue: nil
        ))
    }

    public init(session: URLSession) {
        self.session = session
    }

    public func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw MacCommercialLicenseHTTPError.response
        }
        return (data, response)
    }
}

private final class MacCommercialRedirectRejectingDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

@MainActor
public final class MacCommercialLicenseHTTPTransport:
    MacCommercialLicenseTransporting,
    MacCommercialEmailTransporting,
    MacCommercialStoreVerifying,
    MacCommercialAccountDeleting {
    private let endpoints: MacCommercialLicenseServiceEndpoints
    private let authorizer: any MacCommercialRequestAuthorizing
    private let client: any MacCommercialHTTPPerforming

    public convenience init(
        endpoints: MacCommercialLicenseServiceEndpoints,
        authorizer: any MacCommercialRequestAuthorizing
    ) {
        self.init(
            endpoints: endpoints,
            authorizer: authorizer,
            client: MacCommercialURLSessionHTTPClient()
        )
    }

    public convenience init(
        configuration: MacCommercialLicenseConfiguration,
        authorizer: any MacCommercialRequestAuthorizing
    ) throws {
        guard let endpoints = configuration.serviceEndpoints else {
            throw MacCommercialLicenseHTTPError.endpoint
        }
        self.init(endpoints: endpoints, authorizer: authorizer)
    }

    public init(
        endpoints: MacCommercialLicenseServiceEndpoints,
        authorizer: any MacCommercialRequestAuthorizing,
        client: any MacCommercialHTTPPerforming
    ) {
        self.endpoints = endpoints
        self.authorizer = authorizer
        self.client = client
    }

    public func requestChallenge(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.challengeURL,
            body: body,
            maximumRequestBytes: 1_024,
            maximumResponseBytes: 4_096
        )
    }

    public func submitEnrollment(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.enrollmentURL,
            body: body,
            maximumRequestBytes: 4_096,
            maximumResponseBytes: 8_192
        )
    }

    public func submitRefresh(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.refreshURL,
            body: body,
            maximumRequestBytes: 4_096,
            maximumResponseBytes: 8_192
        )
    }

    public func submitStoreVerification(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.storeVerifyURL,
            body: body,
            maximumRequestBytes: 8_192,
            maximumResponseBytes: 4_096
        )
    }

    public func requestEmailCode(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.emailCodeURL,
            body: body,
            maximumRequestBytes: 1_024,
            maximumResponseBytes: 4_096,
            acceptedStatusCodes: [202],
            authorize: false
        )
    }

    public func createEmailSession(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.emailSessionURL,
            body: body,
            maximumRequestBytes: 1_024,
            maximumResponseBytes: 4_096,
            acceptedStatusCodes: [200],
            authorize: false
        )
    }

    public func deleteAccount(_ body: Data) async throws -> Data {
        try await post(
            url: endpoints.accountDeleteURL,
            body: body,
            maximumRequestBytes: 32,
            maximumResponseBytes: 0,
            acceptedStatusCodes: [204],
            expectEmptyResponse: true
        )
    }

    private func post(
        url: URL,
        body: Data,
        maximumRequestBytes: Int,
        maximumResponseBytes: Int,
        acceptedStatusCodes: Set<Int> = [200],
        authorize: Bool = true,
        expectEmptyResponse: Bool = false
    ) async throws -> Data {
        var mutableBody = body
        defer { Self.wipe(&mutableBody) }
        guard !mutableBody.isEmpty, mutableBody.count <= maximumRequestBytes else {
            throw MacCommercialLicenseHTTPError.input
        }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.httpMethod = "POST"
        request.httpBody = mutableBody
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let authorized = authorize ? try await authorizer.authorize(request) : request
        guard protectedFactsMatch(request, authorized), validHeaders(authorized) else {
            throw MacCommercialLicenseHTTPError.authenticationMutation
        }
        let (responseBody, response) = try await client.data(for: authorized)
        guard response.url == url else {
            throw MacCommercialLicenseHTTPError.redirect
        }
        guard acceptedStatusCodes.contains(response.statusCode) else {
            throw MacCommercialLicenseHTTPError.status(response.statusCode)
        }
        if !expectEmptyResponse {
            guard response.mimeType?.lowercased() == "application/json" else {
                throw MacCommercialLicenseHTTPError.contentType
            }
        }
        if let rawLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard let length = Int(rawLength), length >= 0, length <= maximumResponseBytes else {
                throw MacCommercialLicenseHTTPError.responseSize
            }
        }
        if expectEmptyResponse {
            guard responseBody.isEmpty else {
                throw MacCommercialLicenseHTTPError.responseSize
            }
        } else {
            guard !responseBody.isEmpty, responseBody.count <= maximumResponseBytes else {
                throw MacCommercialLicenseHTTPError.responseSize
            }
        }
        return responseBody
    }

    private static func wipe(_ body: inout Data) {
        _ = body.withUnsafeMutableBytes { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
        body.removeAll(keepingCapacity: false)
    }

    private func protectedFactsMatch(_ original: URLRequest, _ authorized: URLRequest) -> Bool {
        original.url == authorized.url
            && original.httpMethod == authorized.httpMethod
            && original.httpBody == authorized.httpBody
            && original.cachePolicy == authorized.cachePolicy
            && original.timeoutInterval == authorized.timeoutInterval
            && original.httpShouldHandleCookies == authorized.httpShouldHandleCookies
            && original.value(forHTTPHeaderField: "Content-Type")
                == authorized.value(forHTTPHeaderField: "Content-Type")
            && original.value(forHTTPHeaderField: "Accept")
                == authorized.value(forHTTPHeaderField: "Accept")
            && original.value(forHTTPHeaderField: "Cache-Control")
                == authorized.value(forHTTPHeaderField: "Cache-Control")
    }

    private func validHeaders(_ request: URLRequest) -> Bool {
        let fields = request.allHTTPHeaderFields ?? [:]
        guard fields.count <= 32 else { return false }
        var bytes = 0
        for (name, value) in fields {
            bytes += name.utf8.count + value.utf8.count
            if bytes > 8_192 || name.contains("\r") || name.contains("\n")
                || value.contains("\r") || value.contains("\n") {
                return false
            }
        }
        return true
    }
}
