import Foundation
import StoreKit

@MainActor
final class IPadStoreKit2Effect: IPadStoreKitEffecting {
    private var products: [String: Product] = [:]
    private var unfinished: [String: Transaction] = [:]

    func loadProducts(ids: Set<String>) async throws -> [IPadStoreProductDescriptor] {
        let values = try await Product.products(for: ids)
        products = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
        return values.map {
            IPadStoreProductDescriptor(
                id: $0.id,
                displayName: $0.displayName,
                displayPrice: $0.displayPrice,
                kind: $0.type == .nonConsumable ? .nonConsumable : .unsupported
            )
        }
    }

    func purchase(
        productID: String,
        appAccountToken: UUID
    ) async throws -> IPadStorePurchaseEffectResult {
        guard let product = products[productID], product.type == .nonConsumable else {
            throw IPadStorePurchaseError.product
        }
        switch try await product.purchase(options: [.appAccountToken(appAccountToken)]) {
        case .success(let result):
            switch result {
            case .verified(let transaction):
                let reference = reference(transaction)
                unfinished[reference.transactionID] = transaction
                return .verified(reference)
            case .unverified:
                return .unverified
            }
        case .pending:
            return .pending
        case .userCancelled:
            return .cancelled
        @unknown default:
            return .unverified
        }
    }

    func restore(appAccountToken _: UUID) async throws -> [IPadStoreTransactionReference] {
        // Apple requires sync() to be called only after a deliberate Restore action. The
        // coordinator exposes this method only through that action. Do not pre-filter on the
        // current email session's token: a renewed session gets a new token, while the service
        // must authenticate the current account and verify the transaction authoritatively.
        try await AppStore.sync()
        var references: [IPadStoreTransactionReference] = []
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result,
                  transaction.productType == .nonConsumable else { continue }
            references.append(reference(transaction))
        }
        return references
    }

    func finish(transactionID: String) async {
        guard let transaction = unfinished.removeValue(forKey: transactionID) else { return }
        await transaction.finish()
    }

    func transactionUpdates() -> AsyncStream<IPadStoreTransactionReference> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                for await result in Transaction.updates {
                    guard !Task.isCancelled else { break }
                    guard case .verified(let transaction) = result else { continue }
                    let value = Self.reference(transaction)
                    self?.unfinished[value.transactionID] = transaction
                    continuation.yield(value)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func reference(_ transaction: Transaction) -> IPadStoreTransactionReference {
        Self.reference(transaction)
    }

    private static func reference(_ transaction: Transaction) -> IPadStoreTransactionReference {
        IPadStoreTransactionReference(
            transactionID: String(transaction.id),
            productID: transaction.productID,
            appAccountToken: transaction.appAccountToken,
            kind: transaction.productType == .nonConsumable ? .nonConsumable : .unsupported,
            purchasedByAccount: transaction.ownershipType == .purchased,
            revoked: transaction.revocationDate != nil
        )
    }
}
