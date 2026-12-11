// Generated from ui/receiver-display-mode-v1.json. Do not edit.
package com.superconnect.receiver

internal object ReceiverDisplayModeContract {
    const val id = "SC-RECEIVER-DISPLAY-v1"
    const val defaultPreviewAspect = 1.6f
    const val previewMaxWidthFraction = 0.78f
    const val previewMaxHeightFraction = 0.72f
    const val edgeExitRevealDp = 44
    const val edgeExitFullLabelMs = 1800L
    const val edgeExitDockDurationMs = 220L
    const val edgeExitDockedAlpha = 0.42f
}

internal object ReceiverExperienceCopyKeys {
    const val devices = "devices"
    const val settings = "settings"
    const val sendThisDevice = "sendThisDevice"
    const val receiveScreen = "receiveScreen"
    const val connect = "connect"
    const val cancel = "cancel"
    const val stop = "stop"
    const val disconnect = "disconnect"
    const val fullscreen = "fullscreen"
    const val exitFullscreen = "exitFullscreen"
    const val restoreControls = "restoreControls"
    const val viewOnly = "viewOnly"
    const val available = "available"
    const val active = "active"
    const val paused = "paused"
    const val peerNotReady = "peerNotReady"
    const val invalidAddress = "invalidAddress"
    const val invalidPort = "invalidPort"
    const val cancelled = "cancelled"
    const val againStart = "againStart"
    const val internalTesting = "internalTesting"
}

internal object ReceiverExperienceSemantics {
    const val mediaAndControlIndependent = true
    const val streamingDoesNotImplyControl = true
    const val viewOnlySendsNoInput = true
    const val backPreservesSession = true
    const val stopEndsSession = true
    const val unknownPeerControlReasonIsNotExposed = true
}
