package com.superconnect.receiver

fun main() {
    val idle = receiverDisplayChromeState(false, ReceiverDisplayMode.Preview, controlAvailable = true, inputEnabled = true)
    check(idle.idleActionsVisible && !idle.previewVisible && !idle.fullscreenExitVisible)
    check(!idle.inputCaptureEnabled)
    check(!idle.immersive && !idle.floatingControlsVisible)

    val preview = receiverDisplayChromeState(true, ReceiverDisplayMode.Preview, controlAvailable = true, inputEnabled = true)
    check(!preview.idleActionsVisible && preview.previewVisible && !preview.fullscreenExitVisible)
    check(!preview.inputCaptureEnabled)
    check(!preview.immersive && !preview.floatingControlsVisible)

    val passive = receiverDisplayChromeState(true, ReceiverDisplayMode.Fullscreen, controlAvailable = false, inputEnabled = true)
    check(passive.fullscreenExitVisible && passive.immersive)
    check(!passive.inputCaptureEnabled && !passive.floatingControlsVisible)

    val pending = receiverDisplayChromeState(true, ReceiverDisplayMode.Fullscreen,
        controlAvailable = true, inputEnabled = false)
    check(pending.floatingControlsVisible && pending.immersive && !pending.inputCaptureEnabled)

    val fullscreen = receiverDisplayChromeState(true, ReceiverDisplayMode.Fullscreen, controlAvailable = true, inputEnabled = true)
    check(!fullscreen.idleActionsVisible && !fullscreen.previewVisible && fullscreen.fullscreenExitVisible)
    check(fullscreen.inputCaptureEnabled && fullscreen.immersive && fullscreen.floatingControlsVisible)

    check(receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = true, receiverFullscreen = false))
    check(!receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = true, receiverFullscreen = true))
    check(receiverWorkspaceSwitcherVisible(receiverWorkspaceSelected = false, receiverFullscreen = true))
    check(receiverEdgeDockOffset(320, 80) == -240f)
    check(receiverEdgeDockOffset(60, 80) == 0f)
    println("android_receiver_fullscreen_chrome_policy_ok")
}
