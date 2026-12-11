import Foundation

enum MacPrivateReceiverRecoveryPhase: Equatable {
    case steady
    case requestingAnchor
    case awaitingAnchor
    case terminal
}

enum MacPrivateReceiverRecoveryEffect: Equatable {
    case none
    case resetAndRequest
    case release
}

/// Per-owner single-flight policy for the reliable-TCP baseline. It carries no wire feature version
/// and never changes sender stream identity.
struct MacPrivateReceiverRecoveryCoordinator {
    private(set) var phase: MacPrivateReceiverRecoveryPhase = .steady

    var isRecovering: Bool {
        phase == .requestingAnchor || phase == .awaitingAnchor
    }

    mutating func recoverableFailure() -> MacPrivateReceiverRecoveryEffect {
        switch phase {
        case .steady:
            phase = .requestingAnchor
            return .resetAndRequest
        case .requestingAnchor, .awaitingAnchor:
            phase = .terminal
            return .release
        case .terminal:
            return .none
        }
    }

    mutating func requestCompleted(
        _ result: MacPrivateReceiverConnectionCommandResult
    ) -> MacPrivateReceiverRecoveryEffect {
        guard phase == .requestingAnchor else { return .none }
        guard result == .applied else {
            phase = .terminal
            return .release
        }
        phase = .awaitingAnchor
        return .none
    }

    mutating func anchorAccepted() {
        guard isRecovering else { return }
        phase = .steady
    }

    mutating func failClosed() {
        phase = .terminal
    }
}
