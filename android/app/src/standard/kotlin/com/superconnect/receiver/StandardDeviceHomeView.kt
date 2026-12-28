package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.text.TextUtils
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Device-first Android home; it only projects workspace facts and sends navigation intent. */
internal class StandardDeviceHomeView(
    private val context: Context,
    private val onOpenSource: () -> Unit,
    private val onOpenReceiver: () -> Unit,
    private val onStop: () -> Unit,
    private val onOpenSettings: () -> Unit,
) : ScrollView(context) {
    private val session = TextView(context)
    private val sourceButton = Button(context)
    private val receiverButton = Button(context)
    private val stopButton = Button(context)

    init {
        isFillViewport = true
        setBackgroundColor(SuperconnectTheme.canvas)
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(20), dp(42), dp(20), dp(28))
        }
        val title = if (context.packageName.endsWith(".root")) {
            "superconnect_root · ${receiverExperienceCopy(ReceiverExperienceCopyKeys.internalTesting)}"
        } else "Superconnect"
        column.addView(label(title, 22f, Typeface.BOLD).apply {
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            includeFontPadding = false
        })
        column.addView(label(
            receiverExperienceCopy(ReceiverExperienceCopyKeys.devices),
            SuperconnectTheme.secondaryText,
            SuperconnectTheme.headingSize,
            Typeface.BOLD,
        ).withTop(dp(8)))
        column.addView(label(
            "版本 ${versionName()}",
            SuperconnectTheme.supportText,
            SuperconnectTheme.captionSize,
            Typeface.NORMAL,
        ).withTop(dp(4)))

        session.setTextColor(SuperconnectTheme.primaryText)
        session.textSize = SuperconnectTheme.bodyMobileSize
        session.setPadding(dp(16), dp(16), dp(16), dp(16))
        session.setBackgroundColor(SuperconnectTheme.surface)
        column.addView(session.withTop(dp(24)))

        sourceButton.text = receiverExperienceCopy(ReceiverExperienceCopyKeys.sendThisDevice)
        sourceButton.isAllCaps = false
        sourceButton.contentDescription = "投出本机屏幕"
        primaryButton(sourceButton)
        sourceButton.setOnClickListener { onOpenSource() }
        column.addView(sourceButton.withTop(dp(20)))

        receiverButton.text = receiverExperienceCopy(ReceiverExperienceCopyKeys.receiveScreen)
        receiverButton.isAllCaps = false
        receiverButton.contentDescription = "接收其他设备画面"
        secondaryButton(receiverButton)
        receiverButton.setOnClickListener { onOpenReceiver() }
        column.addView(receiverButton.withTop(dp(8)))

        stopButton.text = receiverExperienceCopy(ReceiverExperienceCopyKeys.stop)
        stopButton.isAllCaps = false
        stopButton.contentDescription = "停止当前投屏并断开连接"
        secondaryButton(stopButton)
        stopButton.setOnClickListener { onStop() }
        column.addView(stopButton.withTop(dp(8)))

        column.addView(Button(context).apply {
            text = receiverExperienceCopy(ReceiverExperienceCopyKeys.settings)
            isAllCaps = false
            contentDescription = "打开设备设置"
            setTextColor(SuperconnectTheme.accent)
            background = transparentButton()
            setOnClickListener { onOpenSettings() }
        }.withTop(dp(24)))
        addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
    }

    fun render(state: StandardSourceWorkspaceState) {
        val active = state.connection in setOf(
            StandardSourceConnectionState.Dialing,
            StandardSourceConnectionState.Authenticating,
            StandardSourceConnectionState.Negotiating,
            StandardSourceConnectionState.Recovering,
            StandardSourceConnectionState.Ready,
            StandardSourceConnectionState.Streaming,
            StandardSourceConnectionState.Stopping,
        )
        val input = when (state.intent.inputPolicy) {
            IntentV2InputPolicy.ViewOnly -> "仅查看"
            IntentV2InputPolicy.RemoteControl -> "控制已授权"
            IntentV2InputPolicy.RequestControl -> "等待控制"
        }
        session.text = if (state.isStopping) {
            "正在停止投屏并断开连接，请稍候。"
        } else if (!active) {
            "当前没有活动会话\n选择一个动作开始。"
        } else {
            "当前会话\n${state.connection.displayName()} · $input\n${state.selectedTarget?.displayName ?: "正在准备目标设备"}"
        }
        session.contentDescription = session.text
        sourceButton.text = if (active) "返回投屏" else
            receiverExperienceCopy(ReceiverExperienceCopyKeys.sendThisDevice)
        stopButton.visibility = if (active && !state.isStopping) View.VISIBLE else View.GONE
    }

    private fun versionName(): String = runCatching {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "未知"
    }.getOrDefault("未知")

    private fun label(textValue: String, size: Float, style: Int) = TextView(context).apply {
        text = textValue
        setTextColor(SuperconnectTheme.primaryText)
        textSize = size
        gravity = Gravity.CENTER
        typeface = Typeface.create(Typeface.DEFAULT, style)
    }

    private fun label(textValue: String, color: Int, size: Float, style: Int) =
        label(textValue, size, style).apply { setTextColor(color) }

    private fun primaryButton(button: Button) {
        button.setTextColor(SuperconnectTheme.onAccent)
        button.background = rounded(SuperconnectTheme.accent, SuperconnectTheme.accent)
        button.minHeight = dp(SuperconnectTheme.controlMinHeight)
    }

    private fun secondaryButton(button: Button) {
        button.setTextColor(SuperconnectTheme.primaryText)
        button.background = rounded(SuperconnectTheme.surface, SuperconnectTheme.outline)
        button.minHeight = dp(SuperconnectTheme.controlMinHeight)
    }

    private fun transparentButton() = rounded(0, SuperconnectTheme.outline)

    private fun rounded(fill: Int, stroke: Int) = GradientDrawable().apply {
        cornerRadius = dp(SuperconnectTheme.radius).toFloat()
        setColor(fill)
        setStroke(dp(1), stroke)
    }

    private fun <T : View> T.withTop(margin: Int): T = apply {
        layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = margin }
    }

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
}

private fun StandardSourceConnectionState.displayName(): String = when (this) {
    StandardSourceConnectionState.Idle -> "未连接"
    StandardSourceConnectionState.Dialing -> "正在连接"
    StandardSourceConnectionState.Authenticating -> "身份验证中"
    StandardSourceConnectionState.Negotiating -> "正在协商"
    StandardSourceConnectionState.Recovering -> "正在恢复"
    StandardSourceConnectionState.Ready -> "已连接，等待投屏"
    StandardSourceConnectionState.Streaming -> "正在投屏"
    StandardSourceConnectionState.Stopping -> "正在停止"
    StandardSourceConnectionState.Closed -> "已停止"
    StandardSourceConnectionState.Failed -> "连接失败"
}
