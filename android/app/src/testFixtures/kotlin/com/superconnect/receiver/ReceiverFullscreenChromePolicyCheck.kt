package com.superconnect.receiver

fun main() {
    val idle = receiverDisplayChromeState(false, ReceiverDisplayMode.Preview)
    check(idle.idleActionsVisible && !idle.previewVisible && !idle.fullscreenExitVisible)
    check(!idle.inputCaptureEnabled)
    check(!idle.immersive && !idle.floatingControlsVisible)

    val preview = receiverDisplayChromeState(true, ReceiverDisplayMode.Preview)
    check(!preview.idleActionsVisible && preview.previewVisible && !preview.fullscreenExitVisible)
    check(!preview.inputCaptureEnabled)
    check(!preview.immersive && !preview.floatingControlsVisible)

    val fullscreen = receiverDisplayChromeState(true, ReceiverDisplayMode.Fullscreen)
    check(!fullscreen.idleActionsVisible && !fullscreen.previewVisible && fullscreen.fullscreenExitVisible)
    check(fullscreen.inputCaptureEnabled && fullscreen.immersive && fullscreen.floatingControlsVisible)

    check(receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = true, receiverFullscreen = false))
    check(!receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = true, receiverFullscreen = true))
    check(receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = false, receiverFullscreen = true))
    check(receiverEdgeDockOffset(320, 80) == -240f)
    check(receiverEdgeDockOffset(60, 80) == 0f)
    println("android_receiver_fullscreen_chrome_policy_ok")
}
