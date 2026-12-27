package com.superconnect.receiver

import android.app.Activity
import android.content.Context
import android.content.res.Configuration
import android.graphics.Color
import android.graphics.Typeface
import android.text.TextUtils
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

// uiMode is handled by normal Activity recreation. Sample it before inflating any controls.
internal fun Activity.applySystemAppearance() {
    val night = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
        Configuration.UI_MODE_NIGHT_YES
    SuperconnectTheme.selectNightMode(night)
    setTheme(if (night) android.R.style.Theme_Material_NoActionBar
        else android.R.style.Theme_Material_Light_NoActionBar)
}

/** Passive small-screen preview chrome. It never captures or forwards receiver input. */
internal class ReceiverPreviewChrome(
    context: Context,
    onEnterFullscreen: () -> Unit,
    onOpenPanel: () -> Unit,
) : FrameLayout(context) {
    private val density = resources.displayMetrics.density
    private val phase = TextView(context).apply {
        setTextColor(Color.WHITE)
        textSize = SuperconnectTheme.smallSize
        maxLines = 1
        ellipsize = TextUtils.TruncateAt.END
        background = rounded(0xDD202020.toInt())
        setPadding(px(12), px(6), px(12), px(6))
    }

    init {
        elevation = px(4).toFloat()
        addView(phase, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL))

        val footer = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(actionButton("设置", onOpenPanel, emphasized = false))
            addView(actionButton("进入全屏协作", onEnterFullscreen, emphasized = true).apply {
                contentDescription = "进入全屏协作"
            }, LinearLayout.LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                leftMargin = px(8)
            })
        }
        addView(footer, LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT,
            Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL))
    }

    fun render(snapshot: ReceiverPresentationSnapshot) {
        val copy = receiverPresentationCopy(snapshot)
        if (phase.text != copy.headline) phase.text = copy.headline
        val description = "投屏预览。" + copy.accessibility
        if (contentDescription != description) contentDescription = description
    }

    private fun actionButton(label: String, action: () -> Unit, emphasized: Boolean) =
        Button(context).apply {
            text = label
            isAllCaps = false
            textSize = SuperconnectTheme.smallSize
            setTextColor(if (emphasized) SuperconnectTheme.onAccent else 0xFFE9DFD7.toInt())
            background = rounded(if (emphasized) SuperconnectTheme.accent else 0xCC514A45.toInt())
            setPadding(px(14), px(7), px(14), px(7))
            minWidth = px(64)
            minimumWidth = px(64)
            minHeight = px(48)
            minimumHeight = px(48)
            setOnClickListener { action() }
        }

    private fun rounded(color: Int) = GradientDrawable().apply {
        setColor(color)
        cornerRadius = px(SuperconnectTheme.radius).toFloat()
    }

    private fun px(value: Int) = (value * density).toInt()
}

/** One explicit escape from immersive receiver mode; mode switching never tears down the session. */
internal class ReceiverFullscreenExitButton(
    context: Context,
    onExitFullscreen: () -> Unit,
) : TextView(context) {
    private val density = resources.displayMetrics.density
    private val handler = Handler(Looper.getMainLooper())
    private val dock = Runnable {
        if (visibility != View.VISIBLE || width <= 0) return@Runnable
        animate()
            .x(receiverEdgeDockOffset(width, px(ReceiverDisplayModeContract.edgeExitRevealDp)))
            .alpha(ReceiverDisplayModeContract.edgeExitDockedAlpha)
            .setDuration(ReceiverDisplayModeContract.edgeExitDockDurationMs)
            .start()
    }

    init {
        text = "退出全屏  ‹"
        contentDescription = "退出全屏，返回投屏预览和模式选择"
        setTextColor(Color.WHITE)
        textSize = SuperconnectTheme.smallSize
        setTypeface(typeface, Typeface.BOLD)
        gravity = Gravity.CENTER
        setPadding(px(16), px(10), px(16), px(10))
        background = GradientDrawable().apply {
            setColor(0xC0202020.toInt())
            setStroke(px(1), 0x55FFFFFF)
            cornerRadius = px(22).toFloat()
        }
        elevation = px(8).toFloat()
        isClickable = true
        isFocusable = true
        setOnClickListener { onExitFullscreen() }
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        handler.removeCallbacks(dock)
        animate().cancel()
        if (visibility == View.VISIBLE) {
            post {
                x = 0f
                alpha = 0.92f
                handler.postDelayed(dock, ReceiverDisplayModeContract.edgeExitFullLabelMs)
            }
        } else {
            x = 0f
        }
    }

    override fun onDetachedFromWindow() {
        handler.removeCallbacks(dock)
        animate().cancel()
        super.onDetachedFromWindow()
    }

    private fun px(value: Int) = (value * density).toInt()

}

/** Idle receiver entry point for wireless discovery and other connection settings. */
internal class ReceiverIdleSettingsButton(
    context: Context,
    onOpenPanel: () -> Unit,
) : Button(context) {
    private val density = resources.displayMetrics.density

    init {
        text = "无线连接 / 设置"
        contentDescription = "打开无线连接和接收设置"
        isAllCaps = false
        textSize = SuperconnectTheme.bodySize
        setTextColor(SuperconnectTheme.onAccent)
        setPadding(px(18), px(10), px(18), px(10))
        background = GradientDrawable().apply {
            setColor(SuperconnectTheme.accent)
            cornerRadius = px(22).toFloat()
        }
        elevation = px(6).toFloat()
        setOnClickListener { onOpenPanel() }
    }

    private fun px(value: Int) = (value * density).toInt()
}
