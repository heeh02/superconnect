package com.superconnect.receiver

/** Keeps receiver-only chrome and its first-run coach out of Home/Source workspaces. */
internal class ReceiverChromeVisibilityBridge(
    private val windowController: ReceiverWindowController,
    private val isDisplayReady: () -> Boolean,
    private val setDisplayVisible: (Boolean) -> Unit,
    private val restoreStatus: () -> Unit,
    private val hideStatus: () -> Unit,
) {
    fun setVisible(visible: Boolean) {
        if (isDisplayReady()) {
            setDisplayVisible(visible)
            if (visible) restoreStatus()
        }
        if (!visible) hideStatus()
        windowController.setFirstRunHintVisible(visible)
    }
}
