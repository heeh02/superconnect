package com.superconnect.receiver

/** Assembles the Standard workspace and hides receiver-only chrome outside Receiver. */
internal fun MainActivity.createWorkspaceChromeForRuntime(): EditionWorkspaceChrome {
    val visibility = ReceiverChromeVisibilityBridge(
        windowController,
        { runCatching { receiverDisplayController }.isSuccess },
        { receiverDisplayController.setReceiverChromeVisible(it) },
        { receiverPresentation?.let { receiverDisplayController.renderPresentation(it.snapshot(), statusView) } },
        { statusView.visibility = android.view.View.GONE },
    )
    return if (internalRootControl) AndroidProductFeatures.createWorkspaceChrome(
        this, true, visibility::setVisible,
    ) else AndroidProductFeatures.createWorkspaceChrome(
        this, visibility::setVisible,
    )
}
