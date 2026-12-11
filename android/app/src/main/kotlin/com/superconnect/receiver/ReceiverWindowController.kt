package com.superconnect.receiver

import android.app.Activity
import android.content.Context
import android.os.Build
import android.text.SpannableString
import android.text.Spanned
import android.text.TextUtils
import android.text.style.ForegroundColorSpan
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.WindowInsetsController
import android.widget.FrameLayout
import android.widget.TextView

/** Owns receiver-window chrome without reading connection, decoder, or input state. */
internal class ReceiverWindowController(private val activity: Activity) {
    private var firstRunCard: View? = null
    fun showSystemUi() {
        val window = activity.window
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(true)
            window.insetsController?.show(WindowInsets.Type.systemBars())
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility = View.SYSTEM_UI_FLAG_LAYOUT_STABLE
        }
    }

    fun hideSystemUi() {
        val window = activity.window
        if (Build.VERSION.SDK_INT >= 30) {
            window.setDecorFitsSystemWindows(false)
            window.insetsController?.let {
                it.hide(WindowInsets.Type.systemBars())
                it.systemBarsBehavior =
                    WindowInsetsController.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            }
        } else {
            @Suppress("DEPRECATION")
            window.decorView.systemUiVisibility =
                View.SYSTEM_UI_FLAG_IMMERSIVE_STICKY or View.SYSTEM_UI_FLAG_FULLSCREEN or
                View.SYSTEM_UI_FLAG_HIDE_NAVIGATION or View.SYSTEM_UI_FLAG_LAYOUT_STABLE or
                View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN or View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION
        }
    }

    fun showStatus(
        view: TextView,
        snapshot: ReceiverPresentationSnapshot,
        copy: ReceiverPresentationCopy = receiverPresentationCopy(snapshot),
    ) {
        view.visibility = View.VISIBLE
        val dot = SpannableString("● ").apply {
            setSpan(ForegroundColorSpan(statusColor(snapshot)), 0, 1, Spanned.SPAN_EXCLUSIVE_EXCLUSIVE)
        }
        val action = if (copy.automaticAction.isEmpty()) "" else "\n${copy.automaticAction}"
        view.text = TextUtils.concat(
            "superconnect 接收端\n\n", dot, copy.headline, "\n", copy.detail, action)
        view.contentDescription = copy.accessibility
    }

    fun showFirstRunHint(root: FrameLayout, px: (Int) -> Int) {
        val prefs = activity.getSharedPreferences("sc_ui", Context.MODE_PRIVATE)
        if (prefs.getBoolean("first_run_hint_seen", false)) return
        val metrics = root.resources.displayMetrics
        val chrome = receiverChromeLayout(metrics.widthPixels, metrics.heightPixels, metrics.density)
        val card = android.widget.LinearLayout(activity).apply {
            orientation = android.widget.LinearLayout.VERTICAL
            background = android.graphics.drawable.GradientDrawable().apply {
                setColor(SuperconnectTheme.surface)
                setStroke(px(1), SuperconnectTheme.outline)
                cornerRadius = px(SuperconnectTheme.radiusLarge).toFloat()
            }
            setPadding(
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
                px(SuperconnectTheme.padding),
            )
            addView(TextView(context).apply {
                text = "快速上手"
                setTextColor(SuperconnectTheme.primaryText)
                textSize = SuperconnectTheme.headingSize
                setTypeface(typeface, android.graphics.Typeface.BOLD)
            })
            addView(TextView(context).apply {
                text = "• 单指滑动移动指针，轻点单击，双指轻点右键\n" +
                    "• 双指滑动滚动，双指捏合缩放，按住滑动拖拽\n" +
                    "• 悬浮球 ↖：轻点切换「手指当笔 ✎」，长按打开控制面板"
                setTextColor(SuperconnectTheme.secondaryText)
                textSize = SuperconnectTheme.bodySize
                setLineSpacing(0f, 1.35f)
                setPadding(0, px(SuperconnectTheme.gap), 0, 0)
            })
            addView(android.widget.Button(context).apply {
                text = "知道了"
                isAllCaps = false
                setTextColor(SuperconnectTheme.accent)
                contentDescription = "关闭快速上手提示"
            }, android.widget.LinearLayout.LayoutParams(
                android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
                android.widget.LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply {
                gravity = Gravity.END
                topMargin = px(SuperconnectTheme.gap)
            })
        }
        val layout = FrameLayout.LayoutParams(
            chrome.firstRunHintWidthPx,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.CENTER,
        )
        layout.setMargins(
            chrome.horizontalMarginPx,
            px(SuperconnectTheme.padding),
            chrome.horizontalMarginPx,
            px(SuperconnectTheme.padding),
        )
        root.addView(card, layout)
        firstRunCard = card
        (card.getChildAt(2) as android.widget.Button).setOnClickListener {
            root.removeView(card)
            firstRunCard = null
            prefs.edit().putBoolean("first_run_hint_seen", true).apply()
        }
    }

    fun setFirstRunHintVisible(visible: Boolean) {
        firstRunCard?.visibility = if (visible) View.VISIBLE else View.GONE
    }

    private fun statusColor(snapshot: ReceiverPresentationSnapshot): Int = when (snapshot.tone) {
        ReceiverPresentationTone.Success -> SuperconnectTheme.success
        ReceiverPresentationTone.Busy -> SuperconnectTheme.busy
        ReceiverPresentationTone.Waiting -> SuperconnectTheme.waiting
        ReceiverPresentationTone.Neutral,
        ReceiverPresentationTone.Failure -> SuperconnectTheme.neutral
    }
}
