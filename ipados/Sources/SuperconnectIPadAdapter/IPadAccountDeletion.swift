import Foundation

enum IPadAccountDeletionState: Equatable, Sendable {
    case idle
    case deleting
    case failed
    case succeeded
    case serverDeletedLocalCleanupPartial
}

enum IPadAccountDeletionLocalStatus: Equatable, Sendable {
    case none
    case serverDeleted
    case serverDeletedLocalCleanupPartial
}

struct IPadAccountDeletionEndpoint: Equatable, Sendable {
    let url: URL

    init(emailSessionURL: URL) throws {
        guard var components = URLComponents(
            url: emailSessionURL, resolvingAgainstBaseURL: false
        ), components.scheme == "https",
           components.host?.isEmpty == false,
           components.user == nil,
           components.password == nil,
           components.query == nil,
           components.fragment == nil,
           components.path == "/v1/account/email/session" else {
            throw IPadCommercialHTTPError.endpoint
        }
        components.path = "/v1/account/delete"
        guard let url = components.url else { throw IPadCommercialHTTPError.endpoint }
        self.url = url
    }
}

@MainActor
protocol IPadAccountDeletionTransporting: AnyObject {
    func deleteAccount() async throws
}

/// Executes only the canonical account-deletion request. A success fact exists only for a 204
/// response with no bytes; redirects, JSON success bodies and all other statuses remain failures.
@MainActor
final class IPadAccountDeletionHTTPTransport: IPadAccountDeletionTransporting {
    private static let confirmation = Data(#"{"confirm":true}"#.utf8)
    private let endpoint: IPadAccountDeletionEndpoint
    private let account: any IPadCommercialAccountSession
    private let client: any IPadCommercialHTTPPerforming

    convenience init(
        endpoint: IPadAccountDeletionEndpoint,
        account: any IPadCommercialAccountSession
    ) {
        self.init(
            endpoint: endpoint,
            account: account,
            client: IPadCommercialURLSessionClient()
        )
    }

    init(
        endpoint: IPadAccountDeletionEndpoint,
        account: any IPadCommercialAccountSession,
        client: any IPadCommercialHTTPPerforming
    ) {
        self.endpoint = endpoint
        self.account = account
        self.client = client
    }

    func deleteAccount() async throws {
        var request = URLRequest(
            url: endpoint.url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: 15
        )
        request.httpMethod = "POST"
        request.httpBody = Self.confirmation
        request.httpShouldHandleCookies = false
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        let authorized = try await account.authorize(request)
        guard protectedFactsMatch(request, authorized), validHeaders(authorized) else {
            throw IPadCommercialHTTPError.authenticationMutation
        }
        let (body, response) = try await client.data(for: authorized)
        guard response.url == endpoint.url else { throw IPadCommercialHTTPError.redirect }
        guard response.statusCode == 204 else {
            throw IPadCommercialHTTPError.status(response.statusCode)
        }
        if let rawLength = response.value(forHTTPHeaderField: "Content-Length") {
            guard rawLength == "0" else { throw IPadCommercialHTTPError.responseSize }
        }
        guard body.isEmpty else { throw IPadCommercialHTTPError.responseSize }
    }

    private func protectedFactsMatch(
        _ original: URLRequest, _ authorized: URLRequest
    ) -> Bool {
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
        guard let fields = request.allHTTPHeaderFields, fields.count == 4,
              let authorization = request.value(forHTTPHeaderField: "Authorization"),
              authorization.hasPrefix("Bearer "), authorization.utf8.count > 7,
              authorization.utf8.count <= 2_048 else { return false }
        return fields.allSatisfy { name, value in
            !name.contains("\r") && !name.contains("\n")
                && !value.contains("\r") && !value.contains("\n")
        }
    }
}

/// Fences server completion by both operation identity and the exact email-session owner.
@MainActor
final class IPadAccountDeletionOwner {
    typealias TransportFactory = @MainActor (
        IPadEmailAccountSession
    ) -> any IPadAccountDeletionTransporting
    typealias CurrentSession = @MainActor (IPadEmailAccountSession) -> Bool
    typealias VerifiedCompletion = @MainActor (IPadEmailAccountSession) -> Bool

    private struct Operation: Equatable {
        let generation: UInt64
        let operation: UInt64
        let session: ObjectIdentifier
    }

    private let transportFactory: TransportFactory
    private let isCurrentSession: CurrentSession
    private let verifiedCompletion: VerifiedCompletion
    private weak var session: IPadEmailAccountSession?
    private var task: Task<Void, Never>?
    private(set) var generation: UInt64 = 0
    private(set) var operation: UInt64 = 0
    private(set) var state: IPadAccountDeletionState = .idle
    var onState: ((IPadAccountDeletionState) -> Void)?

    init(
        transportFactory: @escaping TransportFactory,
        isCurrentSession: @escaping CurrentSession,
        verifiedCompletion: @escaping VerifiedCompletion
    ) {
        self.transportFactory = transportFactory
        self.isCurrentSession = isCurrentSession
        self.verifiedCompletion = verifiedCompletion
    }

    func deleteAccount(session: IPadEmailAccountSession) {
        guard state != .deleting, isCurrentSession(session) else { return }
        task?.cancel()
        generation = next(generation)
        operation = next(operation)
        let current = Operation(
            generation: generation,
            operation: operation,
            session: ObjectIdentifier(session)
        )
        self.session = session
        let transport = transportFactory(session)
        setState(.deleting)
        task = Task { @MainActor [weak self, weak session] in
            guard let self, let session else { return }
            do {
                try await transport.deleteAccount()
                try Task.checkCancellation()
                guard self.isCurrent(current, session: session) else { return }
                self.task = nil
                self.session = nil
                let complete = self.verifiedCompletion(session)
                self.setState(
                    complete ? .succeeded : .serverDeletedLocalCleanupPartial
                )
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrent(current, session: session) else { return }
                self.task = nil
                self.setState(.failed)
            }
        }
    }

    func invalidate() {
        task?.cancel()
        task = nil
        session = nil
        generation = next(generation)
        operation = next(operation)
        setState(.idle)
    }

    private func isCurrent(
        _ value: Operation, session: IPadEmailAccountSession
    ) -> Bool {
        generation == value.generation
            && operation == value.operation
            && value.session == ObjectIdentifier(session)
            && self.session === session
            && isCurrentSession(session)
    }

    private func setState(_ value: IPadAccountDeletionState) {
        state = value
        onState?(value)
    }

    private func next(_ value: UInt64) -> UInt64 { value == UInt64.max ? 1 : value + 1 }
}
