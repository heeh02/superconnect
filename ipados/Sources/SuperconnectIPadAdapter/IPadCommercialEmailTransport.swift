import Foundation

/// The only long-lived owner of a plaintext email verification code in this adapter.
final class IPadEmailCodeOwner: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    init() {}

    init(_ code: String) throws {
        try replace(code)
    }

    var hasValue: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !value.isEmpty
    }

    func replace(_ code: String) throws {
        let bytes = Data(code.utf8)
        guard bytes.count == 6, bytes.allSatisfy({ $0 >= 48 && $0 <= 57 }) else {
            clear()
            throw IPadEmailActivationError.invalidCode
        }
        lock.lock()
        wipe(&value)
        value = bytes
        lock.unlock()
    }

    func clear() {
        lock.lock()
        wipe(&value)
        lock.unlock()
    }

    /// Encodes the request while keeping the code's owning buffer private to this object.
    func makeVerificationBody(requestID: String) throws -> Data {
        guard IPadEmailActivationWire.validRequestID(requestID) else {
            throw IPadEmailActivationError.invalidRequestID
        }
        lock.lock()
        defer { lock.unlock() }
        guard let code = String(data: value, encoding: .utf8) else {
            throw IPadEmailActivationError.invalidCode
        }
        return try IPadEmailActivationWire.encodeSessionRequest(
            requestID: requestID, code: code
        )
    }

    deinit { clear() }

    private func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
        data.removeAll(keepingCapacity: false)
    }
}

@MainActor
protocol IPadEmailActivationTransporting: AnyObject {
    func requestEmailCode(email: String) async throws -> IPadEmailCodeIssuedResponse
    func verifyEmailCode(
        requestID: String, code: IPadEmailCodeOwner
    ) async throws -> IPadEmailAccountSessionResponse
}

@MainActor
protocol IPadEmailActivationHTTPPerforming: AnyObject {
    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

@MainActor
final class IPadEmailActivationHTTPTransport: IPadEmailActivationTransporting {
    private let endpoints: IPadEmailActivationEndpoints
    private let client: any IPadEmailActivationHTTPPerforming

    convenience init(endpoints: IPadEmailActivationEndpoints) {
        self.init(endpoints: endpoints, client: IPadEmailURLSessionClient())
    }

    init(
        endpoints: IPadEmailActivationEndpoints,
        client: any IPadEmailActivationHTTPPerforming
    ) {
        self.endpoints = endpoints
        self.client = client
    }

    func requestEmailCode(email: String) async throws -> IPadEmailCodeIssuedResponse {
        let body = try IPadEmailActivationWire.encodeCodeRequest(email: email)
        let response = try await post(
            url: endpoints.codeURL, body: body, expectedStatus: 202
        )
        return try IPadEmailActivationWire.decodeCodeResponse(response)
    }

    func verifyEmailCode(
        requestID: String, code: IPadEmailCodeOwner
    ) async throws -> IPadEmailAccountSessionResponse {
        var body = try code.makeVerificationBody(requestID: requestID)
        defer { wipe(&body) }
        var response = try await post(
            url: endpoints.sessionURL, body: body, expectedStatus: 200
        )
        defer { wipe(&response) }
        return try IPadEmailActivationWire.decodeSessionResponse(response)
    }

    private func post(url: URL, body: Data, expectedStatus: Int) async throws -> Data {
        guard !body.isEmpty, body.count <= 1_024 else {
            throw IPadEmailActivationError.input
        }
        var request = URLRequest(
            url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15
        )
        request.httpMethod = "POST"
        request.httpBody = body
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let (responseBody, response) = try await client.data(for: request)
        guard response.url == url else { throw IPadEmailActivationError.redirect }
        guard response.statusCode == expectedStatus else {
            throw IPadEmailActivationError.status(response.statusCode)
        }
        guard response.mimeType?.lowercased() == "application/json" else {
            throw IPadEmailActivationError.contentType
        }
        if let rawLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard let length = Int(rawLength), length > 0, length <= 1_024 else {
                throw IPadEmailActivationError.responseSize
            }
        }
        guard !responseBody.isEmpty, responseBody.count <= 1_024 else {
            throw IPadEmailActivationError.responseSize
        }
        return responseBody
    }

    private func wipe(_ data: inout Data) {
        guard !data.isEmpty else { return }
        data.resetBytes(in: 0..<data.count)
        data.removeAll(keepingCapacity: false)
    }
}

@MainActor
private final class IPadEmailURLSessionClient: IPadEmailActivationHTTPPerforming {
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
            delegate: IPadEmailRedirectRejectingDelegate(),
            delegateQueue: nil
        )
    }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let response = response as? HTTPURLResponse else {
            throw IPadEmailActivationError.response
        }
        return (data, response)
    }
}

private final class IPadEmailRedirectRejectingDelegate: NSObject, URLSessionTaskDelegate {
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
