import CoreMedia
import Foundation

private enum CheckFailure: Error {
    case failed(String)
}

@MainActor
private final class DeferredEmailTransport: IPadEmailActivationTransporting {
    var codeResponses: [CheckedContinuation<IPadEmailCodeIssuedResponse, Error>] = []
    var sessionResponses: [CheckedContinuation<IPadEmailAccountSessionResponse, Error>] = []
    private(set) var requestedEmails: [String] = []

    func requestEmailCode(email: String) async throws -> IPadEmailCodeIssuedResponse {
        requestedEmails.append(email)
        return try await withCheckedThrowingContinuation { continuation in
            codeResponses.append(continuation)
        }
    }

    func verifyEmailCode(
        requestID: String, code: IPadEmailCodeOwner
    ) async throws -> IPadEmailAccountSessionResponse {
        try await withCheckedThrowingContinuation { continuation in
            sessionResponses.append(continuation)
        }
    }
}

@MainActor
private final class EmailHTTPFixture: IPadEmailActivationHTTPPerforming {
    struct Response {
        let body: Data
        let status: Int
        let mime: String
    }

    var responses: [String: Response] = [:]
    private(set) var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        guard let response = responses[request.url?.path ?? ""] else {
            throw CheckFailure.failed("missing HTTP fixture")
        }
        return (
            response.body,
            HTTPURLResponse(
                url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": response.mime,
                    "Content-Length": String(response.body.count),
                ]
            )!
        )
    }
}

@MainActor
private final class DeferredAccountDeletionHTTP: IPadCommercialHTTPPerforming {
    private(set) var requests: [URLRequest] = []
    private(set) var continuations: [CheckedContinuation<(Data, HTTPURLResponse), Error>] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func respond(index: Int, status: Int, body: Data = Data(), url: URL) {
        continuations[index].resume(returning: (
            body,
            HTTPURLResponse(
                url: url,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": String(body.count)]
            )!
        ))
    }
}

@MainActor
private final class DeferredPassiveStoreVerification: IPadStoreReferenceVerifying {
    private(set) var transactionIDs: [String] = []
    private(set) var continuations: [CheckedContinuation<IPadStoreReferenceReceipt, Error>] = []

    func verifyAppStore(transactionID: String) async throws -> IPadStoreReferenceReceipt {
        transactionIDs.append(transactionID)
        return try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func succeed(index: Int) {
        continuations[index].resume(returning: .init(
            verified: true,
            changed: true,
            authenticatedServerTime: 2_000_000_000
        ))
    }
}

@MainActor
private final class DeferredAccountDeletionEffect: IPadAccountDeletionTransporting {
    private(set) var requestCount = 0
    private(set) var continuations: [CheckedContinuation<Void, Error>] = []

    func deleteAccount() async throws {
        requestCount += 1
        try await withCheckedThrowingContinuation { continuation in
            continuations.append(continuation)
        }
    }

    func succeed(index: Int) {
        continuations[index].resume(returning: ())
    }
}

@MainActor
private final class AccountDeletionLocalState {
    var currentSession: IPadEmailAccountSession?
    var grantCached = true
    var pendingStoreOperation = true
    var receiverRunning = true
    var locked = false
    var cleanupSequence: [String] = []

    init(currentSession: IPadEmailAccountSession) {
        self.currentSession = currentSession
    }
}

@MainActor
private final class ObservableStore: IPadStoreKitEffecting {
    let token = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!
    private var continuation: AsyncStream<IPadStoreTransactionReference>.Continuation?
    private(set) var streamStarted = false

    func loadProducts(ids: Set<String>) async throws -> [IPadStoreProductDescriptor] { [] }
    func purchase(productID: String, appAccountToken: UUID) async throws -> IPadStorePurchaseEffectResult { .cancelled }
    func restore(appAccountToken: UUID) async throws -> [IPadStoreTransactionReference] { [] }
    func finish(transactionID: String) async {}

    func transactionUpdates() -> AsyncStream<IPadStoreTransactionReference> {
        AsyncStream { continuation in
            self.continuation = continuation
            streamStarted = true
        }
    }

    func yield(_ reference: IPadStoreTransactionReference) {
        continuation?.yield(reference)
    }
}

private final class DeferredVideoProcessor: IPadVideoPipelineProcessing, @unchecked Sendable {
    struct Pending {
        let completion: @Sendable (Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>) -> Void
    }

    private let lock = NSLock()
    private var pendingValues: [Pending] = []
    private(set) var submitCount = 0
    private(set) var resetCount = 0

    func prepare(_ input: IPadVideoPipelineInput) throws -> IPadVideoPipelinePrepared {
        IPadVideoPipelinePrepared()
    }

    func submit(
        _ prepared: IPadVideoPipelinePrepared,
        sourceFrameID: UInt64,
        completion: @escaping @Sendable (Result<IPadVideoPipelineFrame, IPadVideoPipelineProcessingError>) -> Void
    ) throws {
        lock.lock()
        submitCount += 1
        pendingValues.append(Pending(completion: completion))
        lock.unlock()
    }

    func reset() {
        lock.lock()
        resetCount += 1
        lock.unlock()
    }

    func fail(_ index: Int) {
        lock.lock()
        let completion = pendingValues[index].completion
        lock.unlock()
        completion(.failure(.fixture))
    }
}

@main
struct IPadEmailActivationGUIWorkerCheck {
    @MainActor
    static func main() async throws {
        print("step=strict")
        try await strictEmailHTTPContract()
        print("step=account-delete")
        try await accountDeletionWaitsForCurrentEmpty204()
        print("step=delete-passive-store-verify")
        try await deletionWaitsForPassiveStoreVerification()
        print("step=isolation")
        try await operationAndGenerationIsolation()
        print("step=grant")
        try await authorizationNeedsSignedGrant()
        print("step=revoke")
        try await revokedStoreEntitlementInvalidates()
        print("step=lifecycle")
        try await authorizedLockedViewRemovalKeepsEntitlementObserver()
        print("step=worker")
        try await workerRejectsStaleAndUnboundedFrames()
        print("step=projection")
        try projectionCoversSharedGUIStates()
        print("ipados_email_activation_gui_worker_ok")
    }

    @MainActor
    private static func deletionWaitsForPassiveStoreVerification() async throws {
        let store = ObservableStore()
        let server = DeferredPassiveStoreVerification()
        let coordinator = try IPadStorePurchaseCoordinator(
            supporterProductID: "com.superconnect.commercial.supporter6.v1",
            allDeviceProductID: "com.superconnect.commercial.all-device66.v1",
            appAccountToken: store.token,
            storeKit: store,
            server: server
        )
        let now = UInt64(Date().timeIntervalSince1970.rounded(.down))
        let account = try IPadEmailAccountSession(
            response: .init(
                sessionToken: Data("passive-store-session".utf8),
                expiresAtUnixSeconds: now + 600
            ),
            appAccountToken: store.token,
            now: now
        )
        let deletion = DeferredAccountDeletionEffect()
        let gate = IPadCommercialAccessGate(
            fixtureAccountSession: account,
            fixturePurchaseCoordinator: coordinator,
            fixtureDeletionTransport: deletion,
            fixtureGrant: .supporter
        )
        coordinator.startObservingTransactions()
        for _ in 0..<100 {
            if store.streamStarted { break }
            await Task.yield()
        }
        store.yield(IPadStoreTransactionReference(
            transactionID: "passive-update",
            productID: coordinator.supporterProductID,
            appAccountToken: store.token,
            kind: .nonConsumable,
            purchasedByAccount: true,
            revoked: false
        ))
        for _ in 0..<100 {
            if coordinator.serverVerificationInFlight { break }
            await Task.yield()
        }
        gate.deleteAccount()
        let authorizationDuringVerify = try await account.authorize(URLRequest(
            url: URL(string: "https://license.superconnect.test/probe")!
        ))
        guard coordinator.serverVerificationInFlight,
              coordinator.fixtureTransactionObservationActive,
              !gate.isAccountDeletionAvailable,
              deletion.requestCount == 0,
              gate.castingAuthorized,
              authorizationDuringVerify.value(forHTTPHeaderField: "Authorization")
                == "Bearer passive-store-session" else {
            throw CheckFailure.failed("deletion raced passive Store verification")
        }

        server.succeed(index: 0)
        for _ in 0..<100 {
            if !coordinator.serverVerificationInFlight { break }
            await Task.yield()
        }
        guard gate.isAccountDeletionAvailable else {
            throw CheckFailure.failed("deletion did not become available after Store verification")
        }
        gate.deleteAccount()
        for _ in 0..<100 {
            if deletion.requestCount == 1 { break }
            await Task.yield()
        }
        let authorizationBefore204 = try await account.authorize(URLRequest(
            url: URL(string: "https://license.superconnect.test/probe")!
        ))
        guard deletion.requestCount == 1,
              !coordinator.fixtureTransactionObservationActive,
              gate.castingAuthorized,
              authorizationBefore204.value(forHTTPHeaderField: "Authorization")
                == "Bearer passive-store-session" else {
            throw CheckFailure.failed("accepted deletion cleaned up before 204")
        }
        deletion.succeed(index: 0)
        for _ in 0..<100 {
            if gate.accountDeletionState == .serverDeletedLocalCleanupPartial { break }
            await Task.yield()
        }
        let authorizationAfter204 = try? await account.authorize(URLRequest(
            url: URL(string: "https://license.superconnect.test/probe")!
        ))
        guard deletion.requestCount == 1,
              !gate.castingAuthorized,
              authorizationAfter204 == nil,
              gate.accountDeletionState == .serverDeletedLocalCleanupPartial else {
            throw CheckFailure.failed("204 did not trigger local lock and cleanup")
        }
    }

    @MainActor
    private static func accountDeletionWaitsForCurrentEmpty204() async throws {
        let sessionURL = URL(
            string: "https://license.superconnect.test/v1/account/email/session"
        )!
        let endpoint = try IPadAccountDeletionEndpoint(emailSessionURL: sessionURL)
        guard endpoint.url.absoluteString
            == "https://license.superconnect.test/v1/account/delete" else {
            throw CheckFailure.failed("account deletion endpoint")
        }
        let now = UInt64(Date().timeIntervalSince1970.rounded(.down))
        let first = try IPadEmailAccountSession(
            response: .init(
                sessionToken: Data("current-session".utf8),
                expiresAtUnixSeconds: now + 600
            ),
            appAccountToken: UUID(),
            now: now
        )
        let local = AccountDeletionLocalState(currentSession: first)
        let http = DeferredAccountDeletionHTTP()
        let owner = IPadAccountDeletionOwner(
            transportFactory: {
                IPadAccountDeletionHTTPTransport(
                    endpoint: endpoint, account: $0, client: http
                )
            },
            isCurrentSession: { local.currentSession === $0 },
            verifiedCompletion: { account in
                account.clear()
                local.cleanupSequence.append("session-cleared")
                local.grantCached = false
                local.cleanupSequence.append("grant-cleared")
                local.pendingStoreOperation = false
                local.cleanupSequence.append("store-state-cleared")
                local.receiverRunning = false
                local.cleanupSequence.append("receiver-stopped")
                local.locked = true
                local.cleanupSequence.append("locked")
                return true
            }
        )

        owner.deleteAccount(session: first)
        owner.deleteAccount(session: first)
        for _ in 0..<100 {
            if http.continuations.count == 1 { break }
            await Task.yield()
        }
        let credentialAtRequestStart = await accountSessionHasCredential(first)
        guard owner.state == .deleting,
              http.requests.count == 1,
              http.requests[0].url == endpoint.url,
              http.requests[0].httpMethod == "POST",
              http.requests[0].httpBody == Data(#"{"confirm":true}"#.utf8),
              http.requests[0].value(forHTTPHeaderField: "Authorization")
                == "Bearer current-session",
              local.cleanupSequence.isEmpty,
              credentialAtRequestStart,
              local.grantCached, local.pendingStoreOperation,
              local.receiverRunning, !local.locked else {
            throw CheckFailure.failed("delete request start mutated local state")
        }
        http.respond(index: 0, status: 500, url: endpoint.url)
        for _ in 0..<100 {
            if owner.state == .failed { break }
            await Task.yield()
        }
        let credentialAfterFailure = await accountSessionHasCredential(first)
        guard owner.state == .failed,
              local.cleanupSequence.isEmpty,
              credentialAfterFailure,
              local.grantCached, local.pendingStoreOperation,
              local.receiverRunning, !local.locked else {
            throw CheckFailure.failed("delete server failure cleared local state")
        }

        owner.deleteAccount(session: first)
        for _ in 0..<100 {
            if http.continuations.count == 2 { break }
            await Task.yield()
        }
        http.respond(
            index: 1,
            status: 204,
            body: Data(#"{}"#.utf8),
            url: endpoint.url
        )
        for _ in 0..<100 {
            if owner.state == .failed { break }
            await Task.yield()
        }
        let credentialAfterNonempty204 = await accountSessionHasCredential(first)
        guard owner.state == .failed,
              local.cleanupSequence.isEmpty,
              credentialAfterNonempty204,
              local.grantCached, local.pendingStoreOperation,
              local.receiverRunning, !local.locked else {
            throw CheckFailure.failed("nonempty 204 cleared local state")
        }

        owner.deleteAccount(session: first)
        for _ in 0..<100 {
            if http.continuations.count == 3 { break }
            await Task.yield()
        }
        let replacement = try IPadEmailAccountSession(
            response: .init(
                sessionToken: Data("replacement-session".utf8),
                expiresAtUnixSeconds: now + 600
            ),
            appAccountToken: UUID(),
            now: now
        )
        local.currentSession = replacement
        owner.invalidate()
        http.respond(index: 2, status: 204, url: endpoint.url)
        for _ in 0..<20 { await Task.yield() }
        let firstAfterStale = await accountSessionHasCredential(first)
        let replacementAfterStale = await accountSessionHasCredential(replacement)
        guard owner.state == .idle,
              local.cleanupSequence.isEmpty,
              firstAfterStale,
              replacementAfterStale,
              local.grantCached, local.pendingStoreOperation,
              local.receiverRunning, !local.locked else {
            throw CheckFailure.failed("stale session deletion completion was accepted")
        }

        owner.deleteAccount(session: replacement)
        for _ in 0..<100 {
            if http.continuations.count == 4 { break }
            await Task.yield()
        }
        http.respond(index: 3, status: 204, url: endpoint.url)
        for _ in 0..<100 {
            if owner.state == .succeeded { break }
            await Task.yield()
        }
        let replacementAfterSuccess = await accountSessionHasCredential(replacement)
        guard owner.state == .succeeded,
              local.cleanupSequence == [
                  "session-cleared", "grant-cleared", "store-state-cleared",
                  "receiver-stopped", "locked",
              ],
              !replacementAfterSuccess,
              !local.grantCached, !local.pendingStoreOperation,
              !local.receiverRunning, local.locked else {
            throw CheckFailure.failed(
                "current empty 204 did not atomically clear and lock "
                    + "state=\(owner.state) sequence=\(local.cleanupSequence) "
                    + "credential=\(replacementAfterSuccess) grant=\(local.grantCached) "
                    + "pending=\(local.pendingStoreOperation) receiver=\(local.receiverRunning) "
                    + "locked=\(local.locked) requests=\(http.requests.count)"
            )
        }
    }

    @MainActor
    private static func accountSessionHasCredential(
        _ session: IPadEmailAccountSession
    ) async -> Bool {
        let probe = URLRequest(
            url: URL(string: "https://license.superconnect.test/account-session-probe")!
        )
        return (try? await session.authorize(probe)) != nil
    }

    @MainActor
    private static func strictEmailHTTPContract() async throws {
        let invalidCode = IPadEmailCodeOwner()
        do {
            try invalidCode.replace("12345")
            throw CheckFailure.failed("short code was accepted")
        } catch IPadEmailActivationError.invalidCode {}
        guard !invalidCode.hasValue else { throw CheckFailure.failed("invalid code was retained") }
        let endpoints = try IPadEmailActivationEndpoints(
            codeURL: URL(string: "https://license.superconnect.test/v1/account/email/code")!,
            sessionURL: URL(string: "https://license.superconnect.test/v1/account/email/session")!
        )
        let fixture = EmailHTTPFixture()
        fixture.responses["/v1/account/email/code"] = .init(
            body: Data(
                #"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"request-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060}"#.utf8
            ), status: 202, mime: "application/json"
        )
        fixture.responses["/v1/account/email/session"] = .init(
            body: Data(
                #"{"contract":"SC-EMAIL-ACTIVATION-v1","sessionToken":"opaque-session","expiresAtUnixSeconds":2000001500}"#.utf8
            ), status: 200, mime: "application/json"
        )
        let transport = IPadEmailActivationHTTPTransport(
            endpoints: endpoints, client: fixture
        )
        let issued = try await transport.requestEmailCode(email: "person@domain.example")
        guard issued.requestID == "request-1",
              issued.expiresAtUnixSeconds == 2_000_000_600,
              issued.resendAfterUnixSeconds == 2_000_000_060 else {
            throw CheckFailure.failed("code response contract")
        }
        let code = try IPadEmailCodeOwner("123456")
        let sessionResponse = try await transport.verifyEmailCode(
            requestID: issued.requestID, code: code
        )
        guard fixture.requests.count == 2,
              fixture.requests[0].httpBody == Data(#"{"email":"person@domain.example"}"#.utf8),
              fixture.requests[1].httpBody == Data(#"{"code":"123456","requestId":"request-1"}"#.utf8),
              fixture.requests[1].value(forHTTPHeaderField: "Authorization") == nil,
              code.hasValue else {
            throw CheckFailure.failed("exact email request contract")
        }
        let account = try IPadEmailAccountSession(
            response: sessionResponse,
            appAccountToken: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!,
            now: 2_000_001_000
        )
        let authorized = try await account.authorize(URLRequest(url: endpoints.sessionURL))
        guard authorized.value(forHTTPHeaderField: "Authorization") == "Bearer opaque-session" else {
            throw CheckFailure.failed("session was not projected as exact Bearer auth")
        }
        fixture.responses["/v1/account/email/code"] = .init(
            body: Data(
                #"{"contract":"SC-EMAIL-ACTIVATION-v1","requestId":"request-1","expiresAtUnixSeconds":2000000600,"resendAfterUnixSeconds":2000000060,"extra":true}"#.utf8
            ), status: 202, mime: "application/json"
        )
        do {
            _ = try await transport.requestEmailCode(email: "person@domain.example")
            throw CheckFailure.failed("extra response key was accepted")
        } catch IPadEmailActivationError.response {}
        code.clear()
        guard !code.hasValue else { throw CheckFailure.failed("code was not overwritten") }
    }

    @MainActor
    private static func operationAndGenerationIsolation() async throws {
        let fake = DeferredEmailTransport()
        let owner = IPadEmailActivationOwner(
            transport: fake,
            now: { 2_000_000_000 },
            accountToken: { UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")! }
        )
        owner.requestCode(email: "first@domain.example")
        for _ in 0..<100 {
            if fake.codeResponses.count == 1 { break }
            await Task.yield()
        }
        owner.requestCode(email: "second@domain.example")
        for _ in 0..<100 {
            if fake.codeResponses.count == 2 { break }
            await Task.yield()
        }
        guard owner.state == .requestingEmailCode, fake.requestedEmails == [
            "first@domain.example", "second@domain.example"
        ], fake.codeResponses.count == 2 else { throw CheckFailure.failed("request state") }
        fake.codeResponses[0].resume(returning: .init(
            requestID: "old", expiresAtUnixSeconds: 2_000_000_600,
            resendAfterUnixSeconds: 2_000_000_060
        ))
        await Task.yield()
        guard owner.state == .requestingEmailCode else {
            throw CheckFailure.failed("stale request mutated state")
        }
        fake.codeResponses[1].resume(returning: .init(
            requestID: "current", expiresAtUnixSeconds: 2_000_000_600,
            resendAfterUnixSeconds: 2_000_000_060
        ))
        await Task.yield()
        guard case .awaitingEmailCode(let requestID, _, _) = owner.state,
              requestID == "current" else { throw CheckFailure.failed("awaiting state") }

        owner.verifyCode("123456")
        for _ in 0..<100 {
            if fake.sessionResponses.count == 1 { break }
            await Task.yield()
        }
        owner.cancel()
        guard fake.sessionResponses.count == 1 else {
            throw CheckFailure.failed("verification request was not started")
        }
        fake.sessionResponses[0].resume(returning: .init(
            sessionToken: Data("late".utf8), expiresAtUnixSeconds: 2_000_000_100
        ))
        await Task.yield()
        guard owner.state == .locked, !owner.codeOwnerHasValue else {
            throw CheckFailure.failed("late verification was accepted")
        }
    }

    @MainActor
    private static func authorizationNeedsSignedGrant() async throws {
        let fake = DeferredEmailTransport()
        let owner = IPadEmailActivationOwner(
            transport: fake,
            now: { 2_000_000_000 },
            accountToken: { UUID() }
        )
        owner.requestCode(email: "person@domain.example")
        for _ in 0..<10 { await Task.yield() }
        fake.codeResponses[0].resume(returning: .init(
            requestID: "current", expiresAtUnixSeconds: 2_000_000_600,
            resendAfterUnixSeconds: 2_000_000_060
        ))
        for _ in 0..<10 { await Task.yield() }
        owner.verifyCode("123456")
        for _ in 0..<10 { await Task.yield() }
        fake.sessionResponses[0].resume(returning: .init(
            sessionToken: Data("opaque-session".utf8), expiresAtUnixSeconds: 2_000_000_100
        ))
        for _ in 0..<10 { await Task.yield() }
        guard case .accountAuthenticated = owner.state,
              !owner.codeOwnerHasValue,
              owner.beginPaymentOrRestore(),
              owner.beginEnrollingDevice(),
              owner.beginRefreshingGrant(),
              owner.state != .authorized,
              owner.acceptVerifiedGrant(IPadCommercialVerifiedGrant(
                  grant: .supporter, offlineGrace: false, expiresAt: 2_000_000_900,
                  graceUntil: 2_000_000_900, version: 1
              )),
              owner.state == .authorized, owner.castingAuthorized else {
            throw CheckFailure.failed("account session unlocked casting")
        }
    }

    @MainActor
    private static func revokedStoreEntitlementInvalidates() async throws {
        let store = IPadStoreFixture()
        let server = IPadStoreReferenceFixture()
        let coordinator = try IPadStorePurchaseCoordinator(
            supporterProductID: "com.superconnect.commercial.supporter6.v1",
            allDeviceProductID: "com.superconnect.commercial.all-device66.v1",
            appAccountToken: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!,
            storeKit: store, server: server
        )
        var invalidated = 0
        coordinator.onEntitlementInvalidated = { invalidated += 1 }
        await coordinator.handleVerifiedUpdate(IPadStoreTransactionReference(
            transactionID: "revoked", productID: "com.superconnect.commercial.supporter6.v1",
            appAccountToken: store.token, kind: .nonConsumable, purchasedByAccount: true,
            revoked: true
        ))
        guard invalidated == 1, server.transactions.isEmpty else {
            throw CheckFailure.failed("revoked entitlement was not fail-closed")
        }
    }

    @MainActor
    private static func authorizedLockedViewRemovalKeepsEntitlementObserver() async throws {
        let store = ObservableStore()
        let server = IPadStoreReferenceFixture()
        let coordinator = try IPadStorePurchaseCoordinator(
            supporterProductID: "com.superconnect.commercial.supporter6.v1",
            allDeviceProductID: "com.superconnect.commercial.all-device66.v1",
            appAccountToken: store.token,
            storeKit: store,
            server: server
        )
        var invalidations = 0
        var activeGrant = true
        var cachedGrant = true
        var receiverContinuationReleased = false
        var invalidationSequence: [String] = []
        coordinator.onEntitlementInvalidated = {
            invalidations += 1
            cachedGrant = false
            invalidationSequence.append("cache-cleared")
            activeGrant = false
            invalidationSequence.append("grant-cleared")
            receiverContinuationReleased = true
            invalidationSequence.append("receiver-continuation-released")
        }
        coordinator.startObservingTransactions()
        for _ in 0..<100 {
            if store.streamStarted { break }
            await Task.yield()
        }
        var codeWiped = false
        var cancelled = false
        IPadCommercialLockedViewLifecycle.handleRemoval(
            castingAuthorized: true,
            wipeCode: { codeWiped = true },
            cancelActivation: {
                cancelled = true
                coordinator.stopObservingTransactions()
            }
        )
        guard store.streamStarted, codeWiped, !cancelled else {
            throw CheckFailure.failed("authorized locked-view removal cancelled entitlement observer")
        }
        store.yield(IPadStoreTransactionReference(
            transactionID: "post-authorization-revoked",
            productID: "com.superconnect.commercial.supporter6.v1",
            appAccountToken: store.token,
            kind: .nonConsumable,
            purchasedByAccount: true,
            revoked: true
        ))
        for _ in 0..<100 {
            if invalidations == 1 { break }
            await Task.yield()
        }
        guard invalidations == 1, !activeGrant, !cachedGrant, receiverContinuationReleased,
              invalidationSequence == [
                  "cache-cleared", "grant-cleared", "receiver-continuation-released"
              ],
              server.transactions.isEmpty else {
            throw CheckFailure.failed("post-authorization revoke did not invalidate in order")
        }

        var userCancelled = false
        IPadCommercialLockedViewLifecycle.handleRemoval(
            castingAuthorized: false,
            wipeCode: {},
            cancelActivation: { userCancelled = true }
        )
        guard userCancelled else {
            throw CheckFailure.failed("non-authorized locked-view removal did not cancel")
        }
        coordinator.stopObservingTransactions()
    }

    private static func workerRejectsStaleAndUnboundedFrames() async throws {
        guard IPadGenerationFence.accepts(current: 7, incoming: 7),
              !IPadGenerationFence.accepts(current: 7, incoming: 6),
              !IPadGenerationFence.accepts(current: 0, incoming: 7) else {
            throw CheckFailure.failed("generation fence primitive")
        }
        let processor = DeferredVideoProcessor()
        let worker = IPadVideoPipelineWorker(processor: processor, maximumInFlight: 2)
        await worker.start(generation: 7)
        let input = IPadVideoPipelineInput(
            payload: Data([0, 0, 0, 1, 0x65]), sourceFrameID: 1
        )
        let first = await worker.submit(input, generation: 7) { _ in }
        let second = await worker.submit(input, generation: 7) { _ in }
        let full = await worker.submit(input, generation: 7) { _ in }
        let stale = await worker.submit(input, generation: 6) { _ in }
        guard first == .accepted, second == .accepted,
              full == .rejected(.maximumInFlight), stale == .rejected(.staleGeneration),
              processor.submitCount == 2 else {
            throw CheckFailure.failed("worker admission fence")
        }
        await worker.start(generation: 8)
        processor.fail(0)
        let staleAfterReset = await worker.submit(
            input, generation: 7, completion: { _ in }
        )
        let currentAfterReset = await worker.submit(
            input, generation: 8, completion: { _ in }
        )
        guard processor.resetCount == 2,
              staleAfterReset == .rejected(.staleGeneration),
              currentAfterReset == .accepted else {
            throw CheckFailure.failed("stale callback polluted new generation")
        }
    }

    private static func projectionCoversSharedGUIStates() throws {
        let expected: [IPadReceiverGUIState] = [
            .locked, .requestingEmailCode, .awaitingEmailCode, .accountAuthenticated,
            .activatedDisconnected, .preview, .connecting, .presenting, .recovering, .terminal,
        ]
        guard IPadReceiverGUIState.allCases == expected,
              IPadWirelessGUIState.allCases == [
                  .disabled, .unavailable, .discovering, .pairing, .listening
              ] else {
            throw CheckFailure.failed("shared GUI projection is incomplete")
        }
        guard IPadGUIProjection.fullscreenHasPersistentTopToolbar == false,
              IPadGUIProjection.exitAffordanceIsAccessibilityReachable else {
            throw CheckFailure.failed("fullscreen GUI contract")
        }
        guard IPadGUIProjection.receiver(
            authorized: true,
            hasSession: true,
            hasDecodedFrame: false,
            fullscreen: true
        ) == .connecting,
              IPadGUIProjection.receiver(
                  authorized: true,
                  hasSession: true,
                  hasDecodedFrame: true,
                  fullscreen: false
              ) == .preview,
              IPadGUIProjection.receiver(
                  authorized: true,
                  hasSession: true,
                  hasDecodedFrame: true,
                  fullscreen: true
              ) == .presenting else {
            throw CheckFailure.failed("fullscreen survived receiver frame loss")
        }
    }
}

@MainActor
private final class IPadStoreFixture: IPadStoreKitEffecting {
    let token = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!
    func loadProducts(ids: Set<String>) async throws -> [IPadStoreProductDescriptor] { [] }
    func purchase(productID: String, appAccountToken: UUID) async throws -> IPadStorePurchaseEffectResult { .cancelled }
    func restore(appAccountToken: UUID) async throws -> [IPadStoreTransactionReference] { [] }
    func finish(transactionID: String) async {}
    func transactionUpdates() -> AsyncStream<IPadStoreTransactionReference> { AsyncStream { $0.finish() } }
}

@MainActor
private final class IPadStoreReferenceFixture: IPadStoreReferenceVerifying {
    private(set) var transactions: [String] = []
    func verifyAppStore(transactionID: String) async throws -> IPadStoreReferenceReceipt {
        transactions.append(transactionID)
        return .init(verified: true, changed: true, authenticatedServerTime: 2_000_000_000)
    }
}
