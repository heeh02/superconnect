package com.superconnect.receiver

import android.app.Activity
import android.view.Gravity
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.FrameLayout
import android.widget.TextView
import kotlin.math.min

/**
 * Sole owner of Android receiver Preview <-> Fullscreen GUI state.
 * Connection, decoder and Rust presentation state remain outside this view-only controller.
 */
internal class ReceiverDisplayModeController(
    private val activity: Activity,
    private val root: FrameLayout,
    private val surfaceView: SurfaceView,
    private val workspaceChrome: EditionWorkspaceChrome,
    private val windowController: ReceiverWindowController,
    onOpenPanel: () -> Unit,
    private val onExitedFullscreen: () -> Unit,
    private val controlAvailable: () -> Boolean,
    private val inputEnabled: () -> Boolean,
) {
    private var mode = ReceiverDisplayMode.Preview
    private var snapshot: ReceiverPresentationSnapshot? = null
    private var videoWidth = 0
    private var videoHeight = 0
    private var floatingControls: View? = null
    private var appliedChrome: ReceiverDisplayChromeState? = null
    private var receiverChromeVisible = true
    private val preview = ReceiverPreviewChrome(
        activity,
        onEnterFullscreen = ::enterFullscreen,
        onOpenPanel = onOpenPanel,
    ).apply { visibility = View.GONE }
    private val exit = ReceiverFullscreenExitButton(
        activity,
        onExitFullscreen = ::exitFullscreen,
    ).apply { visibility = View.GONE }
    private val idleSettings = ReceiverIdleSettingsButton(activity, onOpenPanel).apply {
        visibility = View.GONE
    }

    init {
        root.addView(preview, FrameLayout.LayoutParams(1, 1, Gravity.CENTER))
        // Fullscreen escape is vertically edge-attached; it is never a top toolbar button.
        root.addView(exit, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT,
            Gravity.CENTER_VERTICAL or Gravity.START).apply { leftMargin = 0 })
        root.addView(idleSettings, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL).apply { bottomMargin = px(28) })
        windowController.showSystemUi()
    }

    fun bindFloatingControls(view: View) {
        floatingControls = view
        applyChrome(force = true)
    }

    fun setReceiverChromeVisible(visible: Boolean) {
        if (receiverChromeVisible == visible) return
        receiverChromeVisible = visible
        if (!visible && mode == ReceiverDisplayMode.Fullscreen) {
            mode = ReceiverDisplayMode.Preview
            onExitedFullscreen()
        }
        applyChrome(force = true)
    }

    fun render(next: ReceiverPresentationSnapshot) {
        snapshot = next
        if (!next.showsVideo && mode == ReceiverDisplayMode.Fullscreen) exitFullscreen()
        preview.render(next)
        applyChrome()
    }

    fun renderPresentation(next: ReceiverPresentationSnapshot, statusView: TextView) {
        render(next)
        if (next.showsVideo || !receiverChromeVisible) statusView.visibility = View.GONE
        else windowController.showStatus(statusView, next)
    }

    fun presentationSnapshot(): ReceiverPresentationSnapshot =
        checkNotNull(snapshot) { "receiver presentation has not rendered" }

    fun updateVideoGeometry(width: Int, height: Int) {
        videoWidth = width
        videoHeight = height
        fitSurface()
    }

    fun onRootLayout() = fitSurface()

    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) return
        if (state().immersive) windowController.hideSystemUi() else windowController.showSystemUi()
    }

    fun inputCaptureEnabled(): Boolean = receiverChromeVisible && state().inputCaptureEnabled

    fun isFullscreen(): Boolean = state().immersive

    fun consumeBackPress(): Boolean {
        if (!isFullscreen()) return false
        exitFullscreen()
        return true
    }

    fun enterFullscreen() {
        if (snapshot?.showsVideo != true) return
        mode = ReceiverDisplayMode.Fullscreen
        applyChrome()
    }

    fun exitFullscreen() {
        if (mode != ReceiverDisplayMode.Fullscreen) return
        mode = ReceiverDisplayMode.Preview
        onExitedFullscreen()
        applyChrome()
    }

    private fun applyChrome(force: Boolean = false) {
        val chrome = state()
        if (!force && appliedChrome == chrome) return
        appliedChrome = chrome
        idleSettings.visibility = if (receiverChromeVisible && chrome.idleActionsVisible) View.VISIBLE else View.GONE
        preview.visibility = if (receiverChromeVisible && chrome.previewVisible) View.VISIBLE else View.GONE
        exit.visibility = if (receiverChromeVisible && chrome.fullscreenExitVisible) View.VISIBLE else View.GONE
        // INVISIBLE keeps the draggable control measured while previewing, so its first fullscreen
        // dock calculation cannot use a zero width and place most of the ball beyond the right edge.
        floatingControls?.visibility = if (receiverChromeVisible && chrome.floatingControlsVisible) View.VISIBLE else View.INVISIBLE
        // The receiver role still owns fullscreen state; outside it this is intentionally false.
        workspaceChrome.setReceiverFullscreen(receiverChromeVisible && chrome.immersive)
        if (receiverChromeVisible && chrome.immersive) windowController.hideSystemUi() else windowController.showSystemUi()
        fitSurface()
    }

    private fun fitSurface() {
        val width = root.width
        val height = root.height
        if (width <= 0 || height <= 0 || videoWidth <= 0 || videoHeight <= 0) return
        val (targetWidth, targetHeight) = if (state().previewVisible) {
            receiverPreviewLayout(
                width, height, activity.resources.displayMetrics.density, videoWidth, videoHeight,
            ).let { it.widthPx to it.heightPx }
        } else {
            val scale = min(width.toFloat() / videoWidth, height.toFloat() / videoHeight)
            (videoWidth * scale).toInt() to (videoHeight * scale).toInt()
        }
        updateLayout(surfaceView, targetWidth, targetHeight)
        if (state().previewVisible) {
            val controls = receiverPreviewControls(
                width, height, activity.resources.displayMetrics.density,
                ReceiverPreviewLayout(targetWidth, targetHeight),
            )
            updateLayout(preview, controls.widthPx, controls.heightPx)
        }
    }

    private fun updateLayout(view: View, width: Int, height: Int) {
        val layout = view.layoutParams as FrameLayout.LayoutParams
        if (layout.width == width && layout.height == height) return
        layout.width = width
        layout.height = height
        layout.gravity = Gravity.CENTER
        view.layoutParams = layout
    }

    private fun state(): ReceiverDisplayChromeState = receiverDisplayChromeState(
        snapshot?.showsVideo == true,
        mode,
        controlAvailable = controlAvailable(),
        inputEnabled = inputEnabled() && snapshot?.control == ReceiverPresentationControl.Remote,
    )

    private fun px(value: Int) =
        (value * activity.resources.displayMetrics.density).toInt()
}
