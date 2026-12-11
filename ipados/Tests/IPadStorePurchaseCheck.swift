import Foundation

@MainActor
private final class FakeStoreKit: IPadStoreKitEffecting {
    var products: [IPadStoreProductDescriptor]
    var purchaseResult: IPadStorePurchaseEffectResult = .cancelled
    var restored: [IPadStoreTransactionReference] = []
    private(set) var purchaseTokens: [UUID] = []
    private(set) var finished: [String] = []
    private(set) var restoreCalls = 0

    init(products: [IPadStoreProductDescriptor]) { self.products = products }

    func loadProducts(ids: Set<String>) async throws -> [IPadStoreProductDescriptor] {
        products
    }

    func purchase(
        productID: String,
        appAccountToken: UUID
    ) async throws -> IPadStorePurchaseEffectResult {
        purchaseTokens.append(appAccountToken)
        return purchaseResult
    }

    func restore(appAccountToken: UUID) async throws -> [IPadStoreTransactionReference] {
        restoreCalls += 1
        purchaseTokens.append(appAccountToken)
        return restored
    }

    func finish(transactionID: String) async { finished.append(transactionID) }

    func transactionUpdates() -> AsyncStream<IPadStoreTransactionReference> {
        AsyncStream { $0.finish() }
    }
}

@MainActor
private final class FakeServer: IPadStoreReferenceVerifying {
    var receipt = IPadStoreReferenceReceipt(
        verified: true, changed: true, authenticatedServerTime: 2_000_000_000
    )
    private(set) var transactions: [String] = []

    func verifyAppStore(transactionID: String) async throws -> IPadStoreReferenceReceipt {
        transactions.append(transactionID)
        return receipt
    }
}

@MainActor
private final class FakeAccount: IPadCommercialAccountSession {
    let appAccountToken: UUID
    var mutate = false

    init(token: UUID) { appAccountToken = token }

    func authorize(_ request: URLRequest) async throws -> URLRequest {
        var result = request
        result.setValue("Bearer fixture", forHTTPHeaderField: "Authorization")
        if mutate { result.url = URL(string: "https://other.invalid/v1/store/verify")! }
        return result
    }
}

@MainActor
private final class FakeHTTP: IPadCommercialHTTPPerforming {
    var body = Data(
        #"{"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000}"#.utf8
    )
    var status = 200
    var mime = "application/json"
    var responseURL = URL(string: "https://license.superconnect.test/v1/store/verify")!
    private(set) var requests: [URLRequest] = []

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        requests.append(request)
        let response = HTTPURLResponse(
            url: responseURL,
            statusCode: status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": mime, "Content-Length": String(body.count)]
        )!
        return (body, response)
    }
}

@main
struct IPadStorePurchaseCheck {
    static let supporter = "com.superconnect.commercial.supporter6.v1"
    static let allDevice = "com.superconnect.commercial.all-device66.v1"
    static let token = UUID(uuidString: "550e8400-e29b-41d4-a716-446655440000")!

    @MainActor
    static func main() async throws {
        try await purchaseRequiresServerBeforeFinish()
        try await wrongBindingPendingAndServerRejectionStayLocked()
        try await restoreDeduplicatesAndUpdateReconcilesRevocation()
        try await restoreExistingEntitlementAfterEmailSessionRenewal()
        try await revokedMismatchedAccountDoesNotInvalidate()
        try await transportProtectsReferenceAndResponse()
        print("ipados_store_purchase_ok")
    }

    @MainActor
    static func purchaseRequiresServerBeforeFinish() async throws {
        let store = FakeStoreKit(products: validProducts())
        let server = FakeServer()
        let coordinator = try makeCoordinator(store: store, server: server)
        var refreshes = 0
        coordinator.onSignedGrantRefreshRequired = { refreshes += 1 }
        await coordinator.loadProducts()
        guard case .ready(let products) = coordinator.state, products.count == 2 else {
            throw Failure.state
        }
        store.purchaseResult = .verified(reference("tx-purchase", supporter))
        await coordinator.purchase(productID: supporter)
        guard coordinator.state == .awaitingSignedGrant(verifiedTransactions: 1),
              server.transactions == ["tx-purchase"],
              store.finished == ["tx-purchase"],
              store.purchaseTokens == [token], refreshes == 1 else {
            throw Failure.purchase
        }
    }

    @MainActor
    static func wrongBindingPendingAndServerRejectionStayLocked() async throws {
        let store = FakeStoreKit(products: validProducts())
        let server = FakeServer()
        let coordinator = try makeCoordinator(store: store, server: server)
        var wrong = reference("tx-wrong-account", supporter)
        wrong = IPadStoreTransactionReference(
            transactionID: wrong.transactionID,
            productID: wrong.productID,
            appAccountToken: UUID(),
            kind: wrong.kind,
            purchasedByAccount: true,
            revoked: false
        )
        store.purchaseResult = .verified(wrong)
        await coordinator.purchase(productID: supporter)
        guard coordinator.state == .failed, server.transactions.isEmpty, store.finished.isEmpty else {
            throw Failure.binding
        }

        store.purchaseResult = .pending
        await coordinator.purchase(productID: supporter)
        guard coordinator.state == .pending(supporter), server.transactions.isEmpty else {
            throw Failure.pending
        }

        server.receipt = IPadStoreReferenceReceipt(
            verified: false, changed: false, authenticatedServerTime: 2_000_000_000
        )
        store.purchaseResult = .verified(reference("tx-server-reject", supporter))
        await coordinator.purchase(productID: supporter)
        guard coordinator.state == .failed, store.finished.isEmpty else {
            throw Failure.server
        }
    }

    @MainActor
    static func restoreDeduplicatesAndUpdateReconcilesRevocation() async throws {
        let store = FakeStoreKit(products: validProducts())
        let server = FakeServer()
        let coordinator = try makeCoordinator(store: store, server: server)
        let restored = reference("tx-restore", allDevice)
        store.restored = [restored, restored]
        var refreshes = 0
        coordinator.onSignedGrantRefreshRequired = { refreshes += 1 }
        var invalidations = 0
        coordinator.onEntitlementInvalidated = { invalidations += 1 }
        await coordinator.restore()
        guard coordinator.state == .awaitingSignedGrant(verifiedTransactions: 1),
              server.transactions == ["tx-restore"], store.restoreCalls == 1,
              store.finished.isEmpty, refreshes == 1 else {
            throw Failure.restore
        }

        let revoked = IPadStoreTransactionReference(
            transactionID: "tx-revoked",
            productID: supporter,
            appAccountToken: token,
            kind: .nonConsumable,
            purchasedByAccount: true,
            revoked: true
        )
        await coordinator.handleVerifiedUpdate(revoked)
        guard server.transactions == ["tx-restore"],
              store.finished == ["tx-revoked"], refreshes == 1, invalidations == 1 else {
            throw Failure.update
        }
    }

    @MainActor
    static func restoreExistingEntitlementAfterEmailSessionRenewal() async throws {
        let store = FakeStoreKit(products: validProducts())
        let server = FakeServer()
        let coordinator = try makeCoordinator(store: store, server: server)
        var existing = reference("tx-existing-entitlement", supporter)
        existing = IPadStoreTransactionReference(
            transactionID: existing.transactionID,
            productID: existing.productID,
            appAccountToken: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440001")!,
            kind: existing.kind,
            purchasedByAccount: existing.purchasedByAccount,
            revoked: existing.revoked
        )
        store.restored = [existing]
        var refreshes = 0
        coordinator.onSignedGrantRefreshRequired = { refreshes += 1 }

        await coordinator.restore()

        guard coordinator.state == .awaitingSignedGrant(verifiedTransactions: 1),
              server.transactions == [existing.transactionID],
              store.restoreCalls == 1,
              refreshes == 1 else {
            let evidence = "RED: email-session-restore-dropped-existing-entitlement "
                + "state=\(coordinator.state) server=\(server.transactions) "
                + "refreshes=\(refreshes)\n"
            FileHandle.standardError.write(Data(evidence.utf8))
            throw Failure.restore
        }
    }

    @MainActor
    static func revokedMismatchedAccountDoesNotInvalidate() async throws {
        let store = FakeStoreKit(products: validProducts())
        let server = FakeServer()
        let coordinator = try makeCoordinator(store: store, server: server)
        var invalidations = 0
        coordinator.onEntitlementInvalidated = { invalidations += 1 }

        await coordinator.handleVerifiedUpdate(IPadStoreTransactionReference(
            transactionID: "tx-revoked-wrong-account",
            productID: supporter,
            appAccountToken: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440001")!,
            kind: .nonConsumable,
            purchasedByAccount: true,
            revoked: true
        ))
        guard invalidations == 0, store.finished.isEmpty else {
            let evidence = "RED: revoked-mismatched-account-invalidated "
                + "invalidations=\(invalidations) finished=\(store.finished)\n"
            FileHandle.standardError.write(Data(evidence.utf8))
            throw Failure.update
        }
    }

    @MainActor
    static func transportProtectsReferenceAndResponse() async throws {
        let endpoint = try IPadStoreReferenceEndpoint(
            url: URL(string: "https://license.superconnect.test/v1/store/verify")!
        )
        let account = FakeAccount(token: token)
        let client = FakeHTTP()
        let transport = IPadStoreReferenceHTTPTransport(
            endpoint: endpoint, account: account, client: client
        )
        let receipt = try await transport.verifyAppStore(transactionID: "2000000000001")
        guard receipt.verified, receipt.changed, receipt.authenticatedServerTime == 2_000_000_000,
              client.requests.count == 1,
              client.requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer fixture",
              let body = client.requests[0].httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              Set(json.keys) == ["storefront", "transactionId"],
              json["storefront"] as? String == "app-store" else {
            throw Failure.transport
        }

        account.mutate = true
        do {
            _ = try await transport.verifyAppStore(transactionID: "2000000000002")
            throw Failure.transport
        } catch IPadCommercialHTTPError.authenticationMutation {}

        account.mutate = false
        client.body = Data(
            #"{"contract":"SC-LICENSE-HTTP-v1","verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000,"grant":"supporter"}"#.utf8
        )
        do {
            _ = try await transport.verifyAppStore(transactionID: "2000000000003")
            throw Failure.transport
        } catch IPadCommercialHTTPError.response {}

        client.body = Data(
            #"{"contract":"SC-LICENSE-HTTP-v1","verified":false,"verified":true,"changed":true,"authenticatedServerTimeUnixSeconds":2000000000}"#.utf8
        )
        do {
            _ = try await transport.verifyAppStore(transactionID: "2000000000004")
            throw Failure.transport
        } catch IPadCommercialHTTPError.response {}

        for invalid in [
            "http://license.superconnect.test/v1/store/verify",
            "https://license.superconnect.test/v1/grants/refresh",
            "https://license.superconnect.test/v1/store/verify?account=bad",
        ] {
            do {
                _ = try IPadStoreReferenceEndpoint(url: URL(string: invalid)!)
                throw Failure.endpoint
            } catch IPadCommercialHTTPError.endpoint {}
        }
    }

    static func validProducts() -> [IPadStoreProductDescriptor] {
        [
            IPadStoreProductDescriptor(
                id: supporter, displayName: "支持档", displayPrice: "¥6.00",
                kind: .nonConsumable
            ),
            IPadStoreProductDescriptor(
                id: allDevice, displayName: "全设备互联档", displayPrice: "¥66.00",
                kind: .nonConsumable
            ),
        ]
    }

    static func reference(_ id: String, _ product: String) -> IPadStoreTransactionReference {
        IPadStoreTransactionReference(
            transactionID: id,
            productID: product,
            appAccountToken: token,
            kind: .nonConsumable,
            purchasedByAccount: true,
            revoked: false
        )
    }

    @MainActor
    private static func makeCoordinator(
        store: FakeStoreKit,
        server: FakeServer
    ) throws -> IPadStorePurchaseCoordinator {
        try IPadStorePurchaseCoordinator(
            supporterProductID: supporter,
            allDeviceProductID: allDevice,
            appAccountToken: token,
            storeKit: store,
            server: server
        )
    }

    enum Failure: Error { case state, purchase, binding, pending, server, restore, update, transport, endpoint }
}
