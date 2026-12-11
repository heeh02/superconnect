import SuperconnectDesignSystem

enum DashboardSection: String, CaseIterable, Hashable {
    case devices
    case settings

    var title: String {
        MacReceiverExperienceCopy.text(self == .devices ? .devices : .settings)
    }

    var icon: String {
        switch self {
        case .devices: "rectangle.3.group"
        case .settings: "gearshape"
        }
    }
}

/// Value-only navigation state for the two product workspaces. Keeping this outside SwiftUI makes
/// the permission prompt policy deterministic and prevents a workspace switch from creating an
/// inescapable modal lifecycle.
struct DashboardWorkspaceFlow: Equatable {
    enum Workspace: String, CaseIterable {
        case source
        case receiver

        var title: String {
            MacReceiverExperienceCopy.text(self == .source ? .sendThisDevice : .receiveScreen)
        }

        var icon: String {
            switch self {
            case .source: "arrow.up.right.square"
            case .receiver: "arrow.down.left.square"
            }
        }
    }

    private(set) var workspace: Workspace
    private var sourceOnboardingDeferred = false

    init(initialWorkspace: Workspace = .receiver) {
        workspace = initialWorkspace
    }

    mutating func select(_ workspace: Workspace) {
        self.workspace = workspace
    }

    mutating func deferSourceOnboarding() {
        sourceOnboardingDeferred = true
    }

    mutating func returnToReceiver() {
        sourceOnboardingDeferred = true
        workspace = .receiver
    }

    func shouldPresentSourceOnboarding(
        hostReady: Bool,
        hasActiveSourceConnection: Bool
    ) -> Bool {
        workspace == .source
            && !sourceOnboardingDeferred
            && !hostReady
            && !hasActiveSourceConnection
    }
}
