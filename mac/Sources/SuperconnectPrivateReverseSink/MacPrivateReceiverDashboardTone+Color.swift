import SwiftUI
import SuperconnectDesignSystem

extension MacPrivateReceiverDashboardTone {
    var dashboardColor: Color {
        switch self {
        case .neutral: SuperconnectTheme.neutral
        case .busy: SuperconnectTheme.busy
        case .waiting: SuperconnectTheme.waiting
        case .success: SuperconnectTheme.success
        case .failure: SuperconnectTheme.accent
        }
    }
}
