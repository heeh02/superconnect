package com.superconnect.receiver

/** How an already-connected receiver surface is presented; independent from connection state. */
internal enum class ReceiverDisplayMode { Preview, Fullscreen }

internal data class ReceiverDisplayChromeState(
    val idleActionsVisible: Boolean,
    val previewVisible: Boolean,
    val fullscreenExitVisible: Boolean,
    val floatingControlsVisible: Boolean,
    val inputCaptureEnabled: Boolean,
    val immersive: Boolean,
)

/** Pure GUI policy shared by rendering, input capture, system bars and host fixtures. */
internal fun receiverDisplayChromeState(
    videoPresented: Boolean,
    mode: ReceiverDisplayMode,
    controlAvailable: Boolean,
    inputEnabled: Boolean,
): ReceiverDisplayChromeState {
    val fullscreen = videoPresented && mode == ReceiverDisplayMode.Fullscreen
    return ReceiverDisplayChromeState(
        idleActionsVisible = !videoPresented,
        previewVisible = videoPresented && !fullscreen,
        fullscreenExitVisible = fullscreen,
        floatingControlsVisible = fullscreen && controlAvailable,
        inputCaptureEnabled = fullscreen && controlAvailable && inputEnabled,
        immersive = fullscreen,
    )
}

/** Source setup always keeps navigation; receiver fullscreen gives the canvas to video. */
internal fun receiverWorkspaceSwitcherVisible(
    receiverWorkspaceSelected: Boolean,
    receiverFullscreen: Boolean,
): Boolean = !receiverWorkspaceSelected || !receiverFullscreen

internal fun receiverEdgeDockOffset(controlWidthPx: Int, revealedWidthPx: Int): Float {
    require(controlWidthPx > 0 && revealedWidthPx > 0)
    return -(controlWidthPx - revealedWidthPx.coerceAtMost(controlWidthPx)).toFloat()
}
