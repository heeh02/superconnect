import Foundation

enum IPadStoreProductKind: Equatable, Sendable {
    case nonConsumable
    case unsupported
}

struct IPadStoreProductDescriptor: Equatable, Sendable {
    let id: String
    let displayName: String
    let displayPrice: String
    let kind: IPadStoreProductKind
}

struct IPadStoreTransactionReference: Equatable, Sendable {
    let transactionID: String
    let productID: String
    let appAccountToken: UUID?
    let kind: IPadStoreProductKind
    let purchasedByAccount: Bool
    let revoked: Bool
}

enum IPadStorePurchaseEffectResult: Equatable, Sendable {
    case verified(IPadStoreTransactionReference)
    case unverified
    case pending
    case cancelled
}

@MainActor
protocol IPadStoreKitEffecting: AnyObject {
    func loadProducts(ids: Set<String>) async throws -> [IPadStoreProductDescriptor]
    func purchase(productID: String, appAccountToken: UUID) async throws
        -> IPadStorePurchaseEffectResult
    /// This method is called only from an explicit user Restore action and may invoke AppStore.sync.
    func restore(appAccountToken: UUID) async throws -> [IPadStoreTransactionReference]
    func finish(transactionID: String) async
    func transactionUpdates() -> AsyncStream<IPadStoreTransactionReference>
}

struct IPadStoreReferenceReceipt: Equatable, Sendable {
    let verified: Bool
    let changed: Bool
    let authenticatedServerTime: UInt64
}

@MainActor
protocol IPadStoreReferenceVerifying: AnyObject {
    func verifyAppStore(transactionID: String) async throws -> IPadStoreReferenceReceipt
}

enum IPadStorePurchaseState: Equatable {
    case unavailable
    case loading
    case ready([IPadStoreProductDescriptor])
    case purchasing(String)
    case pending(String)
    case cancelled
    case awaitingSignedGrant(verifiedTransactions: Int)
    case failed
}

enum IPadStorePurchaseError: Error, Equatable {
    case products
    case product
    case transaction
    case accountBinding
    case server
}

@MainActor
final class IPadStorePurchaseCoordinator {
    let supporterProductID: String
    let allDeviceProductID: String
    private let storeKit: any IPadStoreKitEffecting
    private let server: any IPadStoreReferenceVerifying
    private let appAccountToken: UUID
    private(set) var state: IPadStorePurchaseState = .unavailable
    var onState: ((IPadStorePurchaseState) -> Void)?
    var onSignedGrantRefreshRequired: (() -> Void)?
    var onEntitlementInvalidated: (() -> Void)?
    var onServerVerificationInFlightChanged: ((Bool) -> Void)?
    private var updatesTask: Task<Void, Never>?
    private var serverVerificationCount = 0
    private(set) var serverVerificationInFlight = false

    init(
        supporterProductID: String,
        allDeviceProductID: String,
        appAccountToken: UUID,
        storeKit: any IPadStoreKitEffecting,
        server: any IPadStoreReferenceVerifying
    ) throws {
        guard supporterProductID == "com.superconnect.commercial.supporter6.v1",
              allDeviceProductID == "com.superconnect.commercial.all-device66.v1",
              supporterProductID != allDeviceProductID else {
            throw IPadStorePurchaseError.product
        }
        self.supporterProductID = supporterProductID
        self.allDeviceProductID = allDeviceProductID
        self.appAccountToken = appAccountToken
        self.storeKit = storeKit
        self.server = server
    }

    func loadProducts() async {
        update(.loading)
        do {
            let values = try await storeKit.loadProducts(ids: productIDs)
            guard Set(values.map(\.id)) == productIDs,
                  values.count == productIDs.count,
                  values.allSatisfy({
                      $0.kind == .nonConsumable
                          && !$0.displayName.isEmpty
                          && !$0.displayPrice.isEmpty
                  }) else {
                throw IPadStorePurchaseError.products
            }
            update(.ready(values.sorted { $0.id < $1.id }))
        } catch {
            update(.failed)
        }
    }

    func startObservingTransactions() {
        guard updatesTask == nil else { return }
        updatesTask = Task { @MainActor [weak self] in
            guard let self else { return }
            for await reference in storeKit.transactionUpdates() {
                guard !Task.isCancelled else { return }
                await handleVerifiedUpdate(reference)
            }
        }
    }

    func stopObservingTransactions() {
        updatesTask?.cancel()
        updatesTask = nil
    }

#if IPAD_ACCOUNT_DELETION_FIXTURE
    var fixtureTransactionObservationActive: Bool { updatesTask != nil }
#endif

    func purchase(productID: String) async {
        guard productIDs.contains(productID) else { update(.failed); return }
        update(.purchasing(productID))
        do {
            switch try await storeKit.purchase(
                productID: productID,
                appAccountToken: appAccountToken
            ) {
            case .verified(let reference):
                try await reconcile(reference, expectedProductID: productID, finish: true)
            case .unverified:
                update(.failed)
            case .pending:
                update(.pending(productID))
            case .cancelled:
                update(.cancelled)
            }
        } catch {
            update(.failed)
        }
    }

    func restore() async {
        update(.loading)
        do {
            let references = try await storeKit.restore(appAccountToken: appAccountToken)
            var verified = 0
            var seen = Set<String>()
            for reference in references {
                guard productIDs.contains(reference.productID),
                      seen.insert(reference.transactionID).inserted else { continue }
                if reference.revoked {
                    onEntitlementInvalidated?()
                    throw IPadStorePurchaseError.transaction
                }
                try await reconcile(
                    reference,
                    expectedProductID: reference.productID,
                    finish: false,
                    publishState: false,
                    requireCurrentAppAccountToken: false
                )
                verified += 1
            }
            guard verified > 0 else {
                onEntitlementInvalidated?()
                throw IPadStorePurchaseError.transaction
            }
            update(.awaitingSignedGrant(verifiedTransactions: verified))
            onSignedGrantRefreshRequired?()
        } catch {
            update(.failed)
        }
    }

    /// Use for a verified Transaction.updates value, including completion of a pending purchase.
    func handleVerifiedUpdate(_ reference: IPadStoreTransactionReference) async {
        guard productIDs.contains(reference.productID) else { return }
        if reference.revoked {
            guard reference.appAccountToken == appAccountToken,
                  reference.kind == .nonConsumable,
                  reference.purchasedByAccount else { return }
            await storeKit.finish(transactionID: reference.transactionID)
            onEntitlementInvalidated?()
            update(.failed)
            return
        }
        do {
            try await reconcile(
                reference,
                expectedProductID: reference.productID,
                finish: true
            )
        } catch {
            update(.failed)
        }
    }

    private var productIDs: Set<String> { [supporterProductID, allDeviceProductID] }

    private func reconcile(
        _ reference: IPadStoreTransactionReference,
        expectedProductID: String,
        finish: Bool,
        publishState: Bool = true,
        requireCurrentAppAccountToken: Bool = true
    ) async throws {
        guard !reference.transactionID.isEmpty,
              reference.transactionID.utf8.count <= 256,
              reference.productID == expectedProductID,
              reference.kind == .nonConsumable,
              reference.purchasedByAccount,
              !reference.revoked else {
            throw IPadStorePurchaseError.transaction
        }
        guard !requireCurrentAppAccountToken || reference.appAccountToken == appAccountToken else {
            throw IPadStorePurchaseError.accountBinding
        }
        let receipt = try await verifyOnServer(transactionID: reference.transactionID)
        guard receipt.verified, receipt.authenticatedServerTime > 0 else {
            throw IPadStorePurchaseError.server
        }
        if finish { await storeKit.finish(transactionID: reference.transactionID) }
        if publishState {
            update(.awaitingSignedGrant(verifiedTransactions: 1))
            onSignedGrantRefreshRequired?()
        }
    }

    private func update(_ value: IPadStorePurchaseState) {
        state = value
        onState?(value)
    }

    private func verifyOnServer(transactionID: String) async throws -> IPadStoreReferenceReceipt {
        // One explicit purchase/restore and the serial Transaction.updates observer can overlap.
        guard serverVerificationCount < 2 else { throw IPadStorePurchaseError.server }
        serverVerificationCount += 1
        if serverVerificationCount == 1 {
            serverVerificationInFlight = true
            onServerVerificationInFlightChanged?(true)
        }
        defer {
            serverVerificationCount -= 1
            if serverVerificationCount == 0 {
                serverVerificationInFlight = false
                onServerVerificationInFlightChanged?(false)
            }
        }
        return try await server.verifyAppStore(transactionID: transactionID)
    }
}
