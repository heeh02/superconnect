package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Lightweight product settings; engineering counters remain in the active Receiver panel. */
internal class StandardSettingsView(
    context: Context,
    private val onClose: () -> Unit,
) : FrameLayout(context) {
    private val density = resources.displayMetrics.density
    private fun dp(value: Int): Int = (value * density).toInt()

    init {
        setBackgroundColor(SuperconnectTheme.canvas)
        val scroll = ScrollView(context).apply {
            isFillViewport = true
            clipToPadding = false
            setPadding(0, dp(16), 0, dp(24))
        }
        val column = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(20), dp(20), dp(20), dp(20))
        }
        column.addView(text("设备设置", 28f, SuperconnectTheme.primaryText, Typeface.BOLD))
        column.addView(text(
            "常规设置、权限说明与版本信息",
            16f,
            SuperconnectTheme.supportText,
            Typeface.NORMAL,
        ).top(6))
        column.addView(section("版本与更新").top(24))
        column.addView(info("当前版本", versionName()).top(6))
        column.addView(text(
            "所有投屏功能免费使用。请只与信任的设备配对，每次共享屏幕都需要系统确认。",
            14f,
            SuperconnectTheme.secondaryText,
            Typeface.NORMAL,
        ).top(8))

        column.addView(section("权限").top(24))
        column.addView(text(
            "投出本机时，Android 会在开始动作前显示屏幕共享确认。拒绝后可回到投出页面再次请求。",
            14f,
            SuperconnectTheme.secondaryText,
            Typeface.NORMAL,
        ).top(6))
        column.addView(text(
            if (context.packageName == InternalRootAccessPolicy.ROOT_APPLICATION_ID)
                "远程控制需要本次会话同意和系统辅助功能服务。"
            else "投出本机时，对方只能查看画面。接收画面时，双方同意控制并进入全屏后才能回传输入。",
            14f,
            SuperconnectTheme.secondaryText,
            Typeface.NORMAL,
        ).top(8))

        column.addView(section("帮助").top(24))
        column.addView(text(
            "找不到设备时，请先确认双方在同一网络；手动地址入口位于投出本机页面。连接错误可在该页面重试。",
            14f,
            SuperconnectTheme.secondaryText,
            Typeface.NORMAL,
        ).top(6))
        column.addView(Button(context).apply {
            text = "关闭设置"
            isAllCaps = false
            contentDescription = "关闭设备设置"
            setOnClickListener { onClose() }
        }.top(24))
        scroll.addView(column, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        addView(scroll, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.MATCH_PARENT))
    }

    private fun versionName(): String = runCatching {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName ?: "未知"
    }.getOrDefault("未知")

    private fun section(value: String) = text(value, 18f, SuperconnectTheme.primaryText, Typeface.BOLD)

    private fun info(label: String, value: String) = LinearLayout(context).apply {
        orientation = LinearLayout.HORIZONTAL
        addView(text(label, 15f, SuperconnectTheme.secondaryText, Typeface.NORMAL),
            LinearLayout.LayoutParams(0, LayoutParams.WRAP_CONTENT, 1f))
        addView(text(value, 15f, SuperconnectTheme.primaryText, Typeface.BOLD))
    }

    private fun text(value: String, size: Float, color: Int, style: Int) = TextView(context).apply {
        text = value
        textSize = size
        setTextColor(color)
        typeface = Typeface.create(Typeface.DEFAULT, style)
        setLineSpacing(0f, 1.2f)
    }

    private fun <T : View> T.top(margin: Int): T = apply {
        layoutParams = LinearLayout.LayoutParams(
            LinearLayout.LayoutParams.MATCH_PARENT,
            LinearLayout.LayoutParams.WRAP_CONTENT,
        ).apply { topMargin = dp(margin) }
    }
}
