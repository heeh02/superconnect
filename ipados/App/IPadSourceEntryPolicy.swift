import Foundation

struct IPadSourceEntryState: Equatable, Sendable {
    let visible: Bool
    let enabled: Bool
}

/// App-only commercial projection. No grant fact crosses into the source session or wire code.
enum IPadSourceEntryPolicy {
    static func state(for grant: IPadCommercialRuntimeGrant?) -> IPadSourceEntryState {
        let allowed = grant == .allDevice
        return .init(visible: allowed, enabled: allowed)
    }

    static func allowsCapture(
        grant: IPadCommercialRuntimeGrant?, userDidTapSourceEntry: Bool
    ) -> Bool {
        userDidTapSourceEntry && grant == .allDevice
    }
}
