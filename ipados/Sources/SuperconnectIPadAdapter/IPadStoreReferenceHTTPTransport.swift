import CoreFoundation
import Foundation

enum IPadCommercialHTTPError: Error, Equatable {
    case endpoint
    case input
    case authenticationMutation
    case redirect
    case status(Int)
    case contentType
    case responseSize
    case response
}

struct IPadStoreReferenceEndpoint: Equatable, Sendable {
    let url: URL

    init(url: URL) throws {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == "https",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil,
              components.path == "/v1/store/verify" else {
            throw IPadCommercialHTTPError.endpoint
        }
        self.url = url
    }
}

@MainActor
protocol IPadCommercialAccountSession: AnyObject {
    var appAccountToken: UUID { get }
    /// Adds authentication only. URL, method, body and protected headers must remain identical.
    func authorize(_ request: URLRequest) async throws -> URLRequest
}

@MainActor
protocol IPadCommercialHTTPPerforming: AnyObject {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

@MainActor
final class IPadCommercialURLSessionClient: IPadCommercialHTTPPerforming {
    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.tlsMinimumSupportedProtocolVersion = .TLSv12
        session = URLSession(
            configuration: configuration,
            delegate: IPadCommercialRedirectRejectingDelegate(),
            delegateQueue: nil
        )
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw IPadCommercialHTTPError.response
        }
        return (data, response)
    }
}

@MainActor
final class IPadCommercialHTTPTransportCore {
    private let account: any IPadCommercialAccountSession
    private let client: any IPadCommercialHTTPPerforming

    init(
        account: any IPadCommercialAccountSession,
        client: any IPadCommercialHTTPPerforming = IPadCommercialURLSessionClient()
    ) {
        self.account = account
        self.client = client
    }

    func post(
        url: URL,
        body: Data,
        maximumRequestBytes: Int,
        maximumResponseBytes: Int
    ) async throws -> Data {
        guard !body.isEmpty, body.count <= maximumRequestBytes else {
            throw IPadCommercialHTTPError.input
        }
        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let authorized = try await account.authorize(request)
        guard protectedFactsMatch(request, authorized), validHeaders(authorized) else {
            throw IPadCommercialHTTPError.authenticationMutation
        }
        let (responseBody, response) = try await client.data(for: authorized)
        guard response.url == url else { throw IPadCommercialHTTPError.redirect }
        guard response.statusCode == 200 else {
            throw IPadCommercialHTTPError.status(response.statusCode)
        }
        guard response.mimeType?.lowercased() == "application/json" else {
            throw IPadCommercialHTTPError.contentType
        }
        if let rawLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard let length = Int(rawLength), length > 0, length <= maximumResponseBytes else {
                throw IPadCommercialHTTPError.responseSize
            }
        }
        guard !responseBody.isEmpty, responseBody.count <= maximumResponseBytes else {
            throw IPadCommercialHTTPError.responseSize
        }
        return responseBody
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

private final class IPadCommercialRedirectRejectingDelegate: NSObject, URLSessionTaskDelegate {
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
final class IPadStoreReferenceHTTPTransport: IPadStoreReferenceVerifying {
    private let endpoint: IPadStoreReferenceEndpoint
    private let http: IPadCommercialHTTPTransportCore

    convenience init(
        endpoint: IPadStoreReferenceEndpoint,
        account: any IPadCommercialAccountSession
    ) {
        self.init(
            endpoint: endpoint,
            account: account,
            client: IPadCommercialURLSessionClient()
        )
    }

    init(
        endpoint: IPadStoreReferenceEndpoint,
        account: any IPadCommercialAccountSession,
        client: any IPadCommercialHTTPPerforming
    ) {
        self.endpoint = endpoint
        http = IPadCommercialHTTPTransportCore(account: account, client: client)
    }

    func verifyAppStore(transactionID: String) async throws -> IPadStoreReferenceReceipt {
        guard !transactionID.isEmpty, transactionID.utf8.count <= 256,
              !transactionID.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
        else {
            throw IPadCommercialHTTPError.input
        }
        let body = try JSONEncoder().encode(AppStoreReference(
            storefront: "app-store",
            transactionID: transactionID
        ))
        let responseBody = try await http.post(
            url: endpoint.url,
            body: body,
            maximumRequestBytes: 1_024,
            maximumResponseBytes: 4_096
        )
        return try decodeResponse(responseBody)
    }

    private func decodeResponse(_ data: Data) throws -> IPadStoreReferenceReceipt {
        guard let object = IPadCommercialStrictJSON.exactObject(
            data,
            maximumBytes: 4_096,
            keys: [
                  "contract", "verified", "changed", "authenticatedServerTimeUnixSeconds",
            ]
        ),
              object["contract"] as? String == "SC-LICENSE-HTTP-v1",
              object["verified"] as? Bool == true,
              let changed = object["changed"] as? Bool,
              let rawTime = object["authenticatedServerTimeUnixSeconds"] as? NSNumber,
              CFGetTypeID(rawTime) != CFBooleanGetTypeID(),
              rawTime.doubleValue.isFinite,
              rawTime.doubleValue.rounded(.towardZero) == rawTime.doubleValue,
              rawTime.uint64Value > 0,
              rawTime.doubleValue == Double(rawTime.uint64Value) else {
            throw IPadCommercialHTTPError.response
        }
        return IPadStoreReferenceReceipt(
            verified: true,
            changed: changed,
            authenticatedServerTime: rawTime.uint64Value
        )
    }

}

private struct AppStoreReference: Encodable {
    let storefront: String
    let transactionID: String

    private enum CodingKeys: String, CodingKey {
        case storefront
        case transactionID = "transactionId"
    }
}
