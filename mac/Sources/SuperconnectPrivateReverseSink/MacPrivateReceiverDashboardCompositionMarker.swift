import SwiftUI

/// Unstrippable paid-product proof for the receiver-only dashboard and its value projection.
@_cdecl("sc_mac_private_receiver_dashboard_marker")
@inline(never)
public func macPrivateReceiverDashboardCompositionMarker() -> UInt32 {
    [
        String(reflecting: MacPrivateReceiverDashboardPresentation.self),
        String(reflecting: MacPrivateReceiverDashboardProjection.self),
        String(reflecting: MacPrivateReceiverDashboardView<EmptyView>.self),
    ].reduce(0x4453_4842) { seed, name in
        name.utf8.reduce(seed) { ($0 &* 16_777_619) ^ UInt32($1) }
    }
}
