import CryptoKit
import Foundation
import SuperconnectCore

final class MacPrivateReceiverCredentialRecoveryFence: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    func ownerOpened() {
        lock.lock()
        generation = generation == UInt64.max ? 1 : generation + 1
        lock.unlock()
    }

    func snapshot() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func matches(_ candidate: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == candidate
    }

    /// Linearizes a destructive peer action with owner admission. `ownerOpened()` either advances
    /// first and rejects the stale action, or waits until the exact removal and readback finish.
    func performIfCurrent<Value>(
        _ candidate: UInt64,
        _ action: () -> Value
    ) -> Value? {
        lock.lock()
        guard generation == candidate else {
            lock.unlock()
            return nil
        }
        defer { lock.unlock() }
        return action()
    }
}

/// Safe UI projection of one exact cached credential that failed before Session Ready.
/// The canonical peer identity stays module-internal; UI consumers receive only a stable action
/// token, the owner fence and a short one-way fingerprint.
public struct MacPrivateReceiverCredentialRecoveryOffer: Equatable, Sendable {
    public let id: String
    public let context: MacPrivateSessionControlWireContext
    public let deviceLabel: String
    public let peerFingerprint: String
    public let removalFailed: Bool
    let peer: PortableSessionIdentity
    let fenceGeneration: UInt64

    public init(
        failure: MacPrivateReceiverCachedCredentialFailure,
        removalFailed: Bool = false,
        fenceGeneration: UInt64 = 0
    ) {
        let digest = Self.digest(failure.peer.rawValue)
        let short = String(digest.prefix(8))
        let split = short.index(short.startIndex, offsetBy: 4)
        peerFingerprint = "\(short[..<split])-\(short[split...])"
        deviceLabel = "设备 \(peerFingerprint)"
        context = failure.context
        peer = failure.peer
        self.removalFailed = removalFailed
        self.fenceGeneration = fenceGeneration
        id = [
            String(context.owner.rawValue),
            String(context.wireGeneration.rawValue),
            String(context.sessionGeneration.rawValue),
            String(fenceGeneration),
            digest,
        ].joined(separator: ":")
    }

    func reportingRemovalFailure() -> Self {
        .init(
            failure: .init(context: context, peer: peer),
            removalFailed: true,
            fenceGeneration: fenceGeneration
        )
    }

    private static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8))
            .map { String(format: "%02X", $0) }
            .joined()
    }
}

public enum MacPrivateReceiverCredentialForgetResult: Equatable, Sendable {
    case removed
    case stale
    case failed(MacPrivateResponderPlatformError)
}

extension MacPrivateReceiverService {
    func stageCredentialRecovery(_ failure: MacPrivateReceiverCachedCredentialFailure) {
        guard lifecycle == .running,
              exactRecord(failure.context) != nil,
              hasValidCredential(for: failure.peer) else { return }
        pendingCachedCredentialFailure = failure
    }

    /// The old owner must be gone before its action becomes visible. A later owner opening clears
    /// both staged and visible state, so a late dialog action can never delete for a replacement.
    func promoteCredentialRecovery(afterReleased context: MacPrivateSessionControlWireContext) -> Bool {
        guard let failure = pendingCachedCredentialFailure,
              failure.context == context else { return false }
        pendingCachedCredentialFailure = nil
        guard lifecycle == .running, hasValidCredential(for: failure.peer) else { return false }
        let next = MacPrivateReceiverCredentialRecoveryOffer(
            failure: failure,
            fenceGeneration: bridge.credentialRecoveryFence.snapshot()
        )
        let changed = credentialRecovery != next
        credentialRecovery = next
        if changed { MacPrivateReceiverDiagnosticLog.event(.credentialRecoveryOffered) }
        return changed
    }

    @discardableResult
    func invalidateCredentialRecovery() -> Bool {
        let changed = pendingCachedCredentialFailure != nil || credentialRecovery != nil
        pendingCachedCredentialFailure = nil
        credentialRecovery = nil
        return changed
    }

    /// Explicit, peer-specific destructive action. The store is read both before and after removal;
    /// a void Keychain delete is never projected as success without observing that exact account gone.
    @discardableResult
    public func forgetCredential(
        offerID: String
    ) -> MacPrivateReceiverCredentialForgetResult {
        guard lifecycle == .running,
              let offer = credentialRecovery,
              offer.id == offerID,
              exactRecord(offer.context) == nil else {
            return .stale
        }

        guard let result = bridge.credentialRecoveryFence.performIfCurrent(
            offer.fenceGeneration,
            { () -> MacPrivateReceiverCredentialForgetResult in
                guard hasValidCredential(for: offer.peer) else { return .stale }
                let removed = removePairSecret(offer.peer.rawValue)
                guard removed, !hasAnyCredential(for: offer.peer) else {
                    return .failed(.init("credential_remove_failed"))
                }
                return .removed
            }
        ) else { return .stale }

        switch result {
        case .removed:
            credentialRecovery = nil
            MacPrivateReceiverDiagnosticLog.event(.credentialRecoveryRemoved)
            publishPresentation(force: true)
        case .stale:
            credentialRecovery = nil
            publishPresentation(force: true)
        case .failed:
            credentialRecovery = offer.reportingRemovalFailure()
            MacPrivateReceiverDiagnosticLog.event(.credentialRecoveryFailed)
            publishPresentation(force: true)
        }
        return result
    }

    private func hasValidCredential(for peer: PortableSessionIdentity) -> Bool {
        guard var credential = pairSecretStore.secret(for: peer.rawValue) else { return false }
        defer { credential.resetBytes(in: credential.indices) }
        return credential.count == 32
    }

    private func hasAnyCredential(for peer: PortableSessionIdentity) -> Bool {
        guard var credential = pairSecretStore.secret(for: peer.rawValue) else { return false }
        defer { credential.resetBytes(in: credential.indices) }
        return true
    }
}
