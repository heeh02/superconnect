import Foundation

public enum IPadReceiverGUIState: String, CaseIterable, Equatable, Sendable {
    case disconnected
    case preview
    case connecting
    case presenting
    case recovering
    case terminal
}

public enum IPadWirelessGUIState: String, CaseIterable, Equatable, Sendable {
    case disabled
    case unavailable
    case discovering
    case pairing
    case listening
}

public struct IPadGUIProjection: Equatable, Sendable {
    public let state: IPadReceiverGUIState
    public let wireless: IPadWirelessGUIState
    public let isFullscreen: Bool
    public let hasBoundedPreview: Bool

    public static let fullscreenHasPersistentTopToolbar = false
    public static let exitAffordanceIsAccessibilityReachable = true

    public init(
        state: IPadReceiverGUIState,
        wireless: IPadWirelessGUIState,
        isFullscreen: Bool = false,
        hasBoundedPreview: Bool = true
    ) {
        self.state = state
        self.wireless = wireless
        self.isFullscreen = isFullscreen
        self.hasBoundedPreview = hasBoundedPreview
    }

    public static func receiver(
        hasSession: Bool,
        hasDecodedFrame: Bool,
        fullscreen: Bool,
        recovering: Bool = false,
        terminal: Bool = false
    ) -> IPadReceiverGUIState {
        if terminal { return .terminal }
        if recovering { return .recovering }
        if !hasSession { return .disconnected }
        if !hasDecodedFrame { return .connecting }
        if fullscreen { return .presenting }
        return .preview
    }

    public static func wireless(
        listenerAvailable: Bool,
        discovering: Bool,
        pairing: Bool,
        listening: Bool
    ) -> IPadWirelessGUIState {
        if listening { return .listening }
        if pairing { return .pairing }
        if discovering { return .discovering }
        return listenerAvailable ? .unavailable : .disabled
    }
}
