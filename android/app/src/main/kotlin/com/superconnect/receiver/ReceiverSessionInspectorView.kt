package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.view.Gravity
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView

/** Warm, native, read-only Standard receiver session inspector. */
internal class ReceiverSessionInspectorView(
    context: Context,
    private val source: () -> ReceiverSessionInspectorSource,
) : LinearLayout(context) {
    private val density = resources.displayMetrics.density
    private val handler = Handler(Looper.getMainLooper())
    private val phase = label(SuperconnectTheme.bodySize, SuperconnectTheme.primaryText, Typeface.BOLD)
    private val evidence = label(SuperconnectTheme.captionSize, SuperconnectTheme.accent)
    private val action = label(SuperconnectTheme.captionSize, SuperconnectTheme.secondaryText)
    private val bottleneck = label(SuperconnectTheme.captionSize, SuperconnectTheme.tertiaryText)
    private val receiverComplete = valueLabel()
    private val decoderSubmitted = valueLabel()
    private val decoderOutput = valueLabel()
    private val renderCalled = valueLabel()
    private val presented = valueLabel()
    private var lastCopy: ReceiverSessionInspectorCopy? = null
    private var lastRefreshMs = Long.MIN_VALUE

    private val refresh = object : Runnable {
        override fun run() {
            if (!canRefresh()) return
            val now = SystemClock.elapsedRealtime()
            val elapsed = if (lastRefreshMs == Long.MIN_VALUE) REFRESH_INTERVAL_MS
                else (now - lastRefreshMs).coerceAtLeast(0L)
            if (elapsed < REFRESH_INTERVAL_MS) {
                handler.postDelayed(this, REFRESH_INTERVAL_MS - elapsed)
                return
            }
            val facts = source()
            render(receiverSessionInspector(facts.presentation, facts.progress))
            lastRefreshMs = now
            handler.postDelayed(this, REFRESH_INTERVAL_MS)
        }
    }

    init {
        orientation = VERTICAL
        setPadding(
            px(SuperconnectTheme.gap),
            px(SuperconnectTheme.gap),
            px(SuperconnectTheme.gap),
            px(SuperconnectTheme.gap),
        )
        background = GradientDrawable().apply {
            setColor(SuperconnectTheme.canvas)
            setStroke(px(1), SuperconnectTheme.outline)
            cornerRadius = px(SuperconnectTheme.radius).toFloat()
        }

        addView(LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            addView(phase, LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(evidence)
        })
        addView(action, fullWidth(top = 5))
        addView(bottleneck, fullWidth(top = 2, bottom = 5))
        metricRow("接收完整", receiverComplete)
        metricRow("解码提交", decoderSubmitted)
        metricRow("解码输出", decoderOutput)
        metricRow("渲染调用", renderCalled)
        metricRow("系统呈现", presented)
        addView(label(SuperconnectTheme.captionSize, SuperconnectTheme.tertiaryText).apply {
            text = "呈现仅统计 MediaCodec OnFrameRenderedListener 返回的系统证据。"
        }, fullWidth(top = 6))
    }

    override fun onAttachedToWindow() {
        super.onAttachedToWindow()
        scheduleRefresh()
    }

    override fun onDetachedFromWindow() {
        handler.removeCallbacks(refresh)
        super.onDetachedFromWindow()
    }

    override fun onWindowVisibilityChanged(visibility: Int) {
        super.onWindowVisibilityChanged(visibility)
        if (visibility == View.VISIBLE) scheduleRefresh() else handler.removeCallbacks(refresh)
    }

    override fun onVisibilityChanged(changedView: View, visibility: Int) {
        super.onVisibilityChanged(changedView, visibility)
        if (visibility == View.VISIBLE) scheduleRefresh() else handler.removeCallbacks(refresh)
    }

    private fun scheduleRefresh() {
        handler.removeCallbacks(refresh)
        if (canRefresh()) handler.post(refresh)
    }

    private fun canRefresh(): Boolean =
        isAttachedToWindow && windowVisibility == View.VISIBLE && visibility == View.VISIBLE

    private fun render(copy: ReceiverSessionInspectorCopy) {
        if (copy == lastCopy) return
        lastCopy = copy
        phase.text = "当前阶段 · ${copy.phase}"
        evidence.text = copy.evidence
        action.text = "自动动作 · ${copy.autoAction}"
        bottleneck.text = copy.bottleneck
        receiverComplete.text = copy.receiverComplete
        decoderSubmitted.text = copy.decoderSubmitted
        decoderOutput.text = copy.decoderOutput
        renderCalled.text = copy.renderCalled
        presented.text = copy.presented
        contentDescription = listOf(
            phase.text, action.text, bottleneck.text,
            "接收完整 ${copy.receiverComplete}", "解码提交 ${copy.decoderSubmitted}",
            "解码输出 ${copy.decoderOutput}", "渲染调用 ${copy.renderCalled}",
            "系统呈现 ${copy.presented}",
        ).joinToString("；")
    }

    private fun metricRow(title: String, value: TextView) {
        addView(LinearLayout(context).apply {
            orientation = HORIZONTAL
            addView(label(SuperconnectTheme.smallSize, SuperconnectTheme.secondaryText).apply {
                text = title
            },
                LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
            addView(value)
        }, fullWidth(top = 2, bottom = 2))
    }

    private fun valueLabel() = label(
        SuperconnectTheme.smallSize,
        SuperconnectTheme.primaryText,
        Typeface.BOLD,
    ).apply {
        gravity = Gravity.END
    }

    private fun label(size: Float, color: Int, style: Int = Typeface.NORMAL) = TextView(context).apply {
        textSize = size
        setTextColor(color)
        setTypeface(typeface, style)
    }

    private fun fullWidth(top: Int = 0, bottom: Int = 0) =
        LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
            topMargin = px(top)
            bottomMargin = px(bottom)
        }

    private fun px(value: Int): Int = (value * density).toInt()

    private companion object {
        const val REFRESH_INTERVAL_MS = 250L
    }
}
