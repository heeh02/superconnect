// Generated from ui/receiver-display-mode-v1.json. Do not edit.
public enum ReceiverDisplayModeContract {
    public static let id = "SC-RECEIVER-DISPLAY-v1"
    public static let defaultPreviewAspect = 1.6
    public static let previewMaxWidthFraction = 0.78
    public static let previewMaxHeightFraction = 0.72
    public static let edgeExitReveal = 44
    public static let edgeExitFullLabelMs = 1800
    public static let edgeExitDockDurationMs = 220
    public static let edgeExitDockedAlpha = 0.42

    // Pure local policy predicates. Native owners perform local release and observe reset/send receipts.
    public static let desktopInteractiveMirrorEnabled = true
    public static let desktopInteractiveMirrorDefaultOptIn = false
    public static let desktopInteractiveMirrorMacOSExplicitOptInRequired = true

    public static func canCaptureDesktopInteractiveMirror(
        explicitOptIn: Bool,
        sessionReady: Bool,
        recordActive: Bool,
        controlNegotiated: Bool,
        sourceConsent: Bool,
        osInjectionAvailable: Bool,
        presentedGeometryValid: Bool,
        focused: Bool,
        contentHitTest: Bool
    ) -> Bool {
        desktopInteractiveMirrorEnabled &&
            (!desktopInteractiveMirrorMacOSExplicitOptInRequired || explicitOptIn) &&
            sessionReady && recordActive && controlNegotiated && sourceConsent &&
            osInjectionAvailable && presentedGeometryValid && focused && contentHitTest
    }

    public static func requiresInteractiveMirrorRelease(
        explicitOptIn: Bool,
        sessionReady: Bool,
        recordActive: Bool,
        controlNegotiated: Bool,
        sourceConsent: Bool,
        osInjectionAvailable: Bool,
        presentedGeometryValid: Bool,
        focused: Bool,
        disconnected: Bool,
        revoked: Bool
    ) -> Bool {
        disconnected || revoked || !explicitOptIn || !sessionReady || !recordActive ||
            !controlNegotiated || !sourceConsent || !osInjectionAvailable ||
            !presentedGeometryValid || !focused
    }
}

public enum ReceiverExperienceCopyKey: String, CaseIterable {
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

public enum ReceiverExperienceSemantics {
    public static let mediaAndControlIndependent = true
    public static let streamingDoesNotImplyControl = true
    public static let viewOnlySendsNoInput = true
    public static let backPreservesSession = true
    public static let stopEndsSession = true
    public static let unknownPeerControlReasonIsNotExposed = true
}
