import CoreGraphics
import Foundation
import SuperconnectProducer

/// Process-scoped owner for exactly one paid topology mutation. Restore failure deliberately keeps
/// both lease and the latest retry token so disconnect cleanup or an explicit retry can repair it.
public final class PrimaryDisplayTopologyOwner {
    public struct Lease: Hashable, Sendable { fileprivate let id: UUID }

    private let lock = NSLock()
    private let promoteOperation: (CGDirectDisplayID) -> PrimaryDisplayPromotionOutcome
    private let restoreOperation: (PrimaryDisplayController.RestoreToken) -> PrimaryDisplayRestorationOutcome
    private var holder: Lease?
    private var restoreToken: PrimaryDisplayController.RestoreToken?
    private var retainedState: PrimaryDisplayTopologyState?

    public convenience init() {
        self.init(
            promote: { _ in .failed(.targetUnavailable) },
            restore: PrimaryDisplayController.restore
        )
    }

    init(
        promote: @escaping (CGDirectDisplayID) -> PrimaryDisplayPromotionOutcome,
        restore: @escaping (PrimaryDisplayController.RestoreToken) -> PrimaryDisplayRestorationOutcome
    ) {
        promoteOperation = promote
        restoreOperation = restore
    }

    public func makeLease() -> Lease { Lease(id: UUID()) }

    /// Fail-closed process fact used to serialize every app-owned display-graph mutation with the
    /// topology transaction. Any retained authority component blocks mutation until exact restore.
    public var hasRetainedTopology: Bool {
        locked { holder != nil || restoreToken != nil || retainedState != nil }
    }

    public func hasPendingRestore(for lease: Lease) -> Bool {
        locked { holder == lease && restoreToken != nil }
    }

    /// True only after a failed promotion rollback or failed restore. A proven-active lease also
    /// owns a token, but normal session recovery must preserve that topology instead of repairing it.
    public func requiresRestorationRepair(for lease: Lease) -> Bool {
        locked {
            guard holder == lease else { return false }
            if case .restorationFailed? = retainedState { return true }
            return false
        }
    }

    public func promote(_ display: VirtualDisplay, lease: Lease) -> PrimaryDisplayTopologyState {
        promote(displayID: display.displayID, lease: lease) {
            PrimaryDisplayController.promote(display)
        }
    }

    @discardableResult
    func promote(displayID: CGDirectDisplayID, lease: Lease) -> PrimaryDisplayTopologyState {
        promote(displayID: displayID, lease: lease) { promoteOperation(displayID) }
    }

    private func promote(
        displayID: CGDirectDisplayID,
        lease: Lease,
        operation: () -> PrimaryDisplayPromotionOutcome
    ) -> PrimaryDisplayTopologyState {
        locked {
            if let token = restoreToken, let holder {
                if holder != lease { return .busy(activeDisplayID: token.promotedDisplay) }
                return retainedState
                    ?? .restorationFailed(
                        displayID: token.promotedDisplay,
                        error: .restorationTopologyChanged
                    )
            }
            switch operation() {
            case .active(let token):
                holder = lease
                restoreToken = token
                let state = PrimaryDisplayTopologyState.active(
                    displayID: token.promotedDisplay
                )
                retainedState = state
                return state
            case .failed(let error):
                return .promotionFailed(error: error)
            case .restorationRequired(let token, let error):
                holder = lease
                restoreToken = token
                let state = PrimaryDisplayTopologyState.restorationFailed(
                    displayID: token.promotedDisplay, error: error
                )
                retainedState = state
                return state
            }
        }
    }

    @discardableResult
    public func restore(lease: Lease) -> PrimaryDisplayTopologyState {
        locked {
            guard holder == lease, let token = restoreToken else { return .inactive }
            switch restoreOperation(token) {
            case .restored:
                restoreToken = nil
                holder = nil
                retainedState = nil
                return .inactive
            case .retryRequired(let updatedToken, let error):
                restoreToken = updatedToken
                let state = PrimaryDisplayTopologyState.restorationFailed(
                    displayID: updatedToken.promotedDisplay, error: error
                )
                retainedState = state
                return state
            }
        }
    }

    private func locked<Value>(_ body: () -> Value) -> Value {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}
