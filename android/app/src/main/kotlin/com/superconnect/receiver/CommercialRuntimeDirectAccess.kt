package com.superconnect.receiver

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.view.Gravity
import android.view.View
import android.widget.Button
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView

/** Direct-only Runtime SDK composition. Store and legacy callback adapters remain separate. */
internal class CommercialRuntimeDirectAccess(
    private val activity: Activity,
    configuration: CommercialRuntimeConfiguration?,
) : AutoCloseable {
    private val runtime: CommercialRuntimeSdk?
    private var lockedOverlay: View? = null
    private var stateView: TextView? = null
    private var lockedMessage = "请登录并激活"
    private var closed = false

    @Volatile var onAuthorizationChanged: ((CommercialRuntimeAuthorization?) -> Unit)? = null

    init {
        runtime = if (configuration == null) {
            null
        } else {
            runCatching {
                CommercialRuntimeSdk(
                    activity.applicationContext,
                    configuration,
                    object : CommercialRuntimeSdk.Listener {
                    override fun onHostedUrl(url: String, operationGeneration: Long) =
                        activity.runOnUiThread {
                            runtime?.dispatchIfAuthorizationGenerationCurrent(operationGeneration) {
                                if (closed) return@dispatchIfAuthorizationGenerationCurrent
                                stateView?.text = "正在打开登录页面…"
                                runCatching {
                                    activity.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).apply {
                                        addCategory(Intent.CATEGORY_BROWSABLE)
                                    })
                                }.onFailure {
                                    this@CommercialRuntimeDirectAccess.onLocked("无法打开授权页面")
                                }
                            }
                        }

                    override fun onLocked(reason: String, operationGeneration: Long) =
                        activity.runOnUiThread {
                            runtime?.dispatchIfAuthorizationGenerationCurrent(operationGeneration) {
                                if (!closed) this@CommercialRuntimeDirectAccess.onLocked(reason)
                            }
                        }

                    override fun onAuthorized(
                        authorization: CommercialRuntimeAuthorization,
                        operationGeneration: Long,
                    ) = activity.runOnUiThread {
                        runtime?.dispatchIfAuthorizationGenerationCurrent(operationGeneration) {
                            if (!closed) onAuthorizationChanged?.invoke(authorization)
                        }
                    }
                    },
                    proofBuilder = CommercialRuntimeProofBuilder { payload, publicKey ->
                        CommercialRuntimeNative.canonicalDeviceProofMessage(payload, publicKey)
                    },
                )
            }.getOrElse {
                stateView?.text = "暂时无法连接授权服务"
                null
            }
        }
    }

    fun start() { runtime?.start() ?: onLocked("Runtime 配置或 SDK 不可用") }
    fun ensureAccess() { runtime?.ensureAccess() ?: onLocked("Runtime 配置或 SDK 不可用") }
    fun manageAccount() { runtime?.manageAccount() ?: onLocked("Runtime 配置或 SDK 不可用") }
    fun restoreAccess() { runtime?.restoreAccess() ?: onLocked("Runtime 配置或 SDK 不可用") }
    fun signOut() { runtime?.signOut() ?: onLocked("Runtime 配置或 SDK 不可用") }
    fun onResume() { runtime?.onResume() }
    fun renderLocked(root: FrameLayout, onOpenWirelessSettings: () -> Unit = {}) {
        removeLocked(root)
        val density = activity.resources.displayMetrics.density
        fun px(value: Int) = (value * density).toInt()
        fun label(value: String, size: Float, bold: Boolean = false) = TextView(activity).apply {
            text = value; textSize = size; gravity = Gravity.CENTER
            setTextColor(SuperconnectTheme.primaryText); setPadding(px(12), px(10), px(12), px(10))
            if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
        }
        val stack = LinearLayout(activity).apply {
            orientation = LinearLayout.VERTICAL; gravity = Gravity.CENTER_HORIZONTAL
            setPadding(px(24), px(30), px(24), px(30)); setBackgroundColor(SuperconnectTheme.canvas)
        }
        stack.addView(label("激活 Superconnect 正式版", 26f, true))
        stack.addView(label(
            "一次性 ¥28 电脑投屏档 / ¥68 四平台互联档；服务端验证购买、设备绑定和当前发布方向后才会解锁。",
            15f,
        ))
        stateView = label(lockedMessage, 16f, true)
        stack.addView(stateView)
        stack.addView(Button(activity).apply {
            text = "打开登录页面"; isAllCaps = false
            setOnClickListener { ensureAccess() }
        }, buttonParams(px(10)))
        stack.addView(Button(activity).apply {
            text = "恢复购买"; isAllCaps = false
            setOnClickListener { restoreAccess() }
        }, buttonParams(px(8)))
        stack.addView(Button(activity).apply {
            text = "无线连接 / 设置"; isAllCaps = false
            setOnClickListener { onOpenWirelessSettings() }
        }, buttonParams(px(8)))
        stack.addView(label("登录后可以恢复已购买的权益。", 13f))
        val scroll = ScrollView(activity).apply { addView(stack) }
        lockedOverlay = scroll
        root.addView(scroll, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT, FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        root.contentDescription = "商业授权未完成，投屏已锁定"
    }

    fun removeLocked(root: FrameLayout) {
        lockedOverlay?.let(root::removeView)
        lockedOverlay = null; stateView = null; root.contentDescription = null
    }

    override fun close() {
        if (closed) return
        closed = true
        runtime?.close()
    }

    private fun onLocked(reason: String) {
        if (closed) return
        lockedMessage = userMessage(reason)
        stateView?.text = lockedMessage
        onAuthorizationChanged?.invoke(null)
    }

    private fun userMessage(reason: String): String = when {
        reason.contains("account_deleted") -> "账号及授权已删除，请重新验证购买并绑定设备"
        reason.contains("local fence unavailable") -> "本地授权隔离失败；投屏保持锁定"
        reason.contains("revoked") || reason.contains("signed_out") ||
            reason.contains("sign out") -> "已退出或授权已撤销；登录后可恢复有效购买"
        reason.contains("peer platform unbound") ->
            "\u5f53\u524d\u8fde\u63a5\u65b9\u5411\u5c1a\u672a\u9a8c\u8bc1\uff0c\u6295\u5c4f\u4fdd\u6301\u9501\u5b9a"
        reason.contains("direction unavailable") ->
            "\u5f53\u524d\u6388\u6743\u672a\u5305\u542b Android \u63a5\u6536\u65b9\u5411\uff0c\u6295\u5c4f\u4fdd\u6301\u9501\u5b9a"
        reason.contains("pending") || reason.contains("device proof") -> "\u767b\u5f55\u5e76\u6fc0\u6d3b"
        reason.contains("unavailable") || reason.contains("rejected") ||
            reason.contains("mismatch") || reason.contains("worker") || reason.contains("配置") ||
            reason.contains("无法打开") ->
            "暂时无法连接授权服务"
        else -> "请登录并激活"
    }

    private fun buttonParams(top: Int) = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { setMargins(0, top, 0, 0) }
}
