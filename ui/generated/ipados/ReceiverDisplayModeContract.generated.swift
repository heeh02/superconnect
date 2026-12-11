// Generated from ui/receiver-display-mode-v1.json. Do not edit.
internal enum ReceiverDisplayModeContract {
    internal static let id = "SC-RECEIVER-DISPLAY-v1"
    internal static let defaultPreviewAspect = 1.6
    internal static let previewMaxWidthFraction = 0.78
    internal static let previewMaxHeightFraction = 0.72
    internal static let edgeExitReveal = 44
    internal static let edgeExitFullLabelMs = 1800
    internal static let edgeExitDockDurationMs = 220
    internal static let edgeExitDockedAlpha = 0.42
}

internal enum ReceiverExperienceCopyKey: String, CaseIterable {
    case devices = "devices"
    case settings = "settings"
    case sendThisDevice = "sendThisDevice"
    case receiveScreen = "receiveScreen"
    case connect = "connect"
    case cancel = "cancel"
    case stop = "stop"
    case disconnect = "disconnect"
    case fullscreen = "fullscreen"
    case exitFullscreen = "exitFullscreen"
    case restoreControls = "restoreControls"
    case viewOnly = "viewOnly"
    case available = "available"
    case active = "active"
    case paused = "paused"
    case peerNotReady = "peerNotReady"
    case invalidAddress = "invalidAddress"
    case invalidPort = "invalidPort"
    case cancelled = "cancelled"
    case againStart = "againStart"
    case internalTesting = "internalTesting"
}

internal enum ReceiverExperienceSemantics {
    internal static let mediaAndControlIndependent = true
    internal static let streamingDoesNotImplyControl = true
    internal static let viewOnlySendsNoInput = true
    internal static let backPreservesSession = true
    internal static let stopEndsSession = true
    internal static let unknownPeerControlReasonIsNotExposed = true
}
