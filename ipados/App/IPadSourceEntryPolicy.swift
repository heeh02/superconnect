import Foundation

struct IPadSourceEntryState: Equatable, Sendable {
    let visible: Bool
    let enabled: Bool
}

/// An automatic reconnect can deliver another media-ready event. It cannot start a second picker.
enum IPadSourceEntryPolicy {
    static func allowsCapture(
        userDidTapSourceEntry: Bool, hasEndpoint: Bool, alreadyStarted: Bool
    ) -> Bool {
        userDidTapSourceEntry && hasEndpoint && !alreadyStarted
    }
}
