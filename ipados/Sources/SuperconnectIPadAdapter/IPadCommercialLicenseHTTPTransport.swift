import Foundation

struct IPadCommercialLicenseServiceEndpoints: Equatable, Sendable {
    let challengeURL: URL
    let enrollmentURL: URL
    let refreshURL: URL

    init(refreshURL: URL) throws {
        guard var components = URLComponents(url: refreshURL, resolvingAgainstBaseURL: false),
              components.scheme == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path == "/v1/grants/refresh" else {
            throw IPadCommercialHTTPError.endpoint
        }
        self.refreshURL = refreshURL
        components.path = "/v1/device/challenge"
        guard let challengeURL = components.url else { throw IPadCommercialHTTPError.endpoint }
        self.challengeURL = challengeURL
        components.path = "/v1/device/enroll"
        guard let enrollmentURL = components.url else { throw IPadCommercialHTTPError.endpoint }
        self.enrollmentURL = enrollmentURL
    }
}

@MainActor
protocol IPadCommercialLicenseTransporting: AnyObject {
    func requestChallenge(_ body: Data) async throws -> Data
    func submitEnrollment(_ body: Data) async throws -> Data
    func submitRefresh(_ body: Data) async throws -> Data
}

@MainActor
final class IPadCommercialLicenseHTTPTransport: IPadCommercialLicenseTransporting {
    private let endpoints: IPadCommercialLicenseServiceEndpoints
    private let http: IPadCommercialHTTPTransportCore

    convenience init(
        endpoints: IPadCommercialLicenseServiceEndpoints,
        account: any IPadCommercialAccountSession
    ) {
        self.init(
            endpoints: endpoints,
            account: account,
            client: IPadCommercialURLSessionClient()
        )
    }

    init(
        endpoints: IPadCommercialLicenseServiceEndpoints,
        account: any IPadCommercialAccountSession,
        client: any IPadCommercialHTTPPerforming
    ) {
        self.endpoints = endpoints
        http = IPadCommercialHTTPTransportCore(account: account, client: client)
    }

    func requestChallenge(_ body: Data) async throws -> Data {
        try await http.post(
            url: endpoints.challengeURL,
            body: body,
            maximumRequestBytes: 1_024,
            maximumResponseBytes: 4_096
        )
    }

    func submitEnrollment(_ body: Data) async throws -> Data {
        try await http.post(
            url: endpoints.enrollmentURL,
            body: body,
            maximumRequestBytes: 4_096,
            maximumResponseBytes: 8_192
        )
    }

    func submitRefresh(_ body: Data) async throws -> Data {
        try await http.post(
            url: endpoints.refreshURL,
            body: body,
            maximumRequestBytes: 4_096,
            maximumResponseBytes: 8_192
        )
    }
}
