import Foundation
import SuperconnectCore

/// Async typed adapter over the platform-owned secure credential store. Secret bytes are never logged
/// or retained as object state; a pending write owns them only until its scheduled store operation runs.
public final class MacPrivateResponderPairSecretCredentialStore: MacPrivateResponderCredentialStore {
    private let store: any PairSecretStore
    private let scheduler: any MacPrivateResponderWorkScheduling
    private let lock = NSLock()
    private var pendingWrites = Set<MacPrivateResponderOperationContext>()

    public init(
        store: any PairSecretStore,
        scheduler: any MacPrivateResponderWorkScheduling
    ) {
        self.store = store
        self.scheduler = scheduler
    }

    public func load(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<MacPrivateResponderCredentialRead>
        ) -> Void
    ) {
        scheduler.schedule { [store] in
            let read: MacPrivateResponderCredentialRead
            if let secret = store.secret(for: peer) {
                read = secret.count == 32 ? .present(secret) : .unavailable
            } else {
                read = .missing
            }
            completion(.init(context: context, result: .success(read)))
        }
    }

    public func write(
        context: MacPrivateResponderOperationContext,
        peer: String,
        credential: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Void>) -> Void
    ) {
        lock.lock()
        let inserted = pendingWrites.insert(context).inserted
        lock.unlock()
        guard inserted else {
            scheduler.schedule {
                completion(.init(
                    context: context,
                    result: .failure(MacPrivateResponderPlatformError(
                        "credential_duplicate_operation"
                    ))
                ))
            }
            return
        }
        scheduler.schedule { [weak self, store] in
            guard let self, self.takePendingWrite(context) else { return }
            guard credential.count == 32 else {
                completion(.init(
                    context: context,
                    result: .failure(MacPrivateResponderPlatformError(
                        "credential_invalid_length"
                    ))
                ))
                return
            }
            let accepted: Bool
            switch store.storeIfAbsent(credential, for: peer) {
            case .inserted, .unchanged: accepted = store.secret(for: peer) == credential
            case .conflict, .unavailable: accepted = false
            }
            guard accepted else {
                completion(.init(
                    context: context,
                    result: .failure(MacPrivateResponderPlatformError(
                        "credential_write_failed"
                    ))
                ))
                return
            }
            completion(.init(context: context, result: .success(())))
        }
    }

    public func cancelWrite(context: MacPrivateResponderOperationContext) {
        lock.lock()
        pendingWrites.remove(context)
        lock.unlock()
    }

    private func takePendingWrite(_ context: MacPrivateResponderOperationContext) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return pendingWrites.remove(context) != nil
    }
}
