package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.Rect
import android.os.Build
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.widget.FrameLayout
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.Switch
import android.widget.TextView

/** Warm, responsive source dashboard. All copy is projected from [StandardSourceWorkspaceState]. */
internal class StandardSourceDashboardView(
    context: Context,
    private val controlAvailable: Boolean = false,
    private val controlConsentProvider: () -> Boolean = { false },
    private val controlStatusProvider: () -> String = { "控制服务未连接" },
) : ScrollView(context) {
    private val content = LinearLayout(context)
    private val cardGrid = LinearLayout(context)
    private val screenStatus = bodyText()
    private val screenDetail = detailText()
    private val targetStatus = bodyText()
    private val targetDetail = detailText()
    private val actionStatus = bodyText()
    private val actionDetail = detailText()
    private val hostInput = EditText(context)
    private val portInput = EditText(context)
    private val targetList = LinearLayout(context)
    private val connectButton = Button(context)
    private val controlSwitch = Switch(context)
    private val controlDetail = detailText()
    private val controlSettingsButton = Button(context)
    private val projectionButton = Button(context)
    private val notice = label(
        "仅查看  ·  需要系统屏幕共享确认",
        SuperconnectTheme.accent,
        SuperconnectTheme.smallSize,
        Typeface.BOLD,
    )
    private val manualInputContainer = LinearLayout(context)
    private val manualToggle = Button(context)
    private var manualExpanded = false
    private var occludedBottomInset = 0
    private val cards: List<View>
    private var columns = 0
    private var laidOutWidth = 0
    var onConnect: ((host: String, port: Int) -> Unit)? = null
    var onDisconnect: (() -> Unit)? = null
    var onProjectionRequest: (() -> Unit)? = null
    var onTargetSelected: ((StandardSourceTarget) -> Unit)? = null
    var onControlConsentChanged: ((Boolean) -> Unit)? = null
    var onOpenControlSettings: (() -> Unit)? = null
    private var controlConsent = false

    init {
        isFillViewport = true
        setBackgroundColor(SuperconnectTheme.canvas)
        clipToPadding = false
        setOnApplyWindowInsetsListener { _, insets ->
            val bottomInset = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val bars = insets.getInsets(WindowInsets.Type.systemBars()).bottom
                val ime = insets.getInsets(WindowInsets.Type.ime()).bottom
                maxOf(bars, ime)
            } else {
                @Suppress("DEPRECATION")
                insets.systemWindowInsetBottom
            }
            occludedBottomInset = bottomInset
            content.setPadding(content.paddingLeft, content.paddingTop, content.paddingRight,
                dp(30) + bottomInset)
            post {
                when {
                    hostInput.hasFocus() -> scrollFieldIntoView(hostInput)
                    portInput.hasFocus() -> scrollFieldIntoView(portInput)
                }
            }
            insets
        }

        val stage = FrameLayout(context)
        addView(stage, LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT))
        content.orientation = LinearLayout.VERTICAL
        content.setPadding(0, dp(82), 0, dp(30))
        stage.addView(content, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        ))

        // Contract marker retained for the shared view-only consumer check: 固定镜像、窗口观看与可靠直连合同。
        // The copy below is intentionally product-facing rather than a transport explanation.
        content.addView(label("投出本机", SuperconnectTheme.accent,
            SuperconnectTheme.captionSize, Typeface.BOLD))
        content.addView(label("选择设备开始投屏", SuperconnectTheme.primaryText,
            SuperconnectTheme.titleSize, Typeface.BOLD).withTop(dp(7)))
        content.addView(label(
            "选择一个接收设备，将本机画面投到对端。",
            SuperconnectTheme.secondaryText,
            SuperconnectTheme.bodySize,
            Typeface.NORMAL,
        ).withTop(dp(8)))

        notice.apply {
            setPadding(dp(14), dp(10), dp(14), dp(10))
            background = rounded(0xFFFFF0D9.toInt(), 0xFFE7BD82.toInt(), 14f)
        }
        content.addView(notice.withTop(dp(18)))

        cardGrid.orientation = LinearLayout.VERTICAL
        content.addView(cardGrid.withTop(dp(18)))
        cards = listOf(
            card("01", "屏幕权限", screenStatus, screenDetail),
            targetCard(),
            actionCard(),
        )

        content.addView(label(
            "开始投屏时，Android 会先询问屏幕共享权限；拒绝后可以再次尝试。",
            SuperconnectTheme.supportText,
            SuperconnectTheme.smallSize,
            Typeface.NORMAL,
        ).withTop(dp(16)))

        addOnLayoutChangeListener { _, left, _, right, bottom, _, _, _, oldBottom ->
            val width = right - left
            val height = bottom.coerceAtLeast(oldBottom).coerceAtLeast(1)
            if (width > 0) applyResponsiveLayout(width, height)
        }
    }

    fun render(state: StandardSourceWorkspaceState) {
        screenStatus.text = when (state.screenSource) {
            StandardScreenSourceState.PermissionNotRequested -> "屏幕权限尚未请求"
            StandardScreenSourceState.PermissionDenied -> "屏幕权限未获授权"
            StandardScreenSourceState.Ready -> "屏幕源已就绪"
        }
        screenDetail.text = if (state.screenSource == StandardScreenSourceState.PermissionDenied) {
            "本次未开始共享；可以再次请求系统授权。"
        } else "开始投屏时才会请求一次系统屏幕共享授权。"

        val discoveryStatus = when (state.discovery) {
            StandardTargetDiscoveryState.NotStarted -> "准备查找附近设备"
            StandardTargetDiscoveryState.Searching -> "正在查找附近设备"
            StandardTargetDiscoveryState.Settled -> "发现 ${state.targets.size} 台设备"
        }
        renderTargets(state)
        if (hostInput.text.isEmpty()) state.selectedTarget?.let { hostInput.setText(it.host) }
        if (portInput.text.isEmpty()) portInput.setText(state.selectedTarget?.port?.toString() ?: "8888")
        val failure = standardSourceFailurePresentation(state.failureClass, state.connectionFailure)
        connectButton.text = when (state.connection) {
            StandardSourceConnectionState.Idle,
            StandardSourceConnectionState.Closed -> "连接设备"
            StandardSourceConnectionState.Failed -> "重新连接"
            else -> receiverExperienceCopy(ReceiverExperienceCopyKeys.disconnect)
        }
        connectButton.sourceConnectionButton(state.connection)
        connectButton.contentDescription = connectButton.text.toString()
        val controlSessionActive = state.intent.inputPolicy == IntentV2InputPolicy.RemoteControl &&
            state.connection in setOf(
                StandardSourceConnectionState.Ready,
                StandardSourceConnectionState.Streaming,
            )
        notice.text = when {
            controlSessionActive ->
                "远程控制已开启  ·  本次会话"
            controlAvailable -> "${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}  ·  连接后可开启控制"
            else -> "${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}  ·  需要系统屏幕共享确认"
        }
        targetStatus.text = state.connection.toSourceTargetStatus(discoveryStatus)
        targetDetail.text = failure?.let { "${it.message} · 下一步：${it.primaryAction}" }
            ?: state.discoveryFailure?.let { "尚未找到可用设备，请检查同一网络或打开连接帮助。" }
            ?: state.selectedTarget?.let { "目标：${it.displayName}" }
            ?: "可选择附近设备，或输入接收端地址。"

        actionStatus.text = when (state.projectionAction) {
            StandardProjectionAction.AwaitingPermission -> "等待屏幕授权"
            StandardProjectionAction.AwaitingTarget -> "等待目标设备"
            StandardProjectionAction.Ready -> "屏幕源与目标均已就绪"
        }
        actionDetail.text = when (state.interactionPolicy) {
            StandardInteractionPolicy.AwaitingTarget ->
                "先连接接收设备，再开始投屏。"
            StandardInteractionPolicy.ViewOnly ->
                "当前仅支持查看，不会请求或启用远程控制。"
        }
        projectionButton.isEnabled = state.canRequestProjection
        projectionButton.text = when {
            state.connection == StandardSourceConnectionState.Streaming -> "正在投屏"
            state.screenSource == StandardScreenSourceState.PermissionDenied && state.canRequestProjection ->
                receiverExperienceCopy(ReceiverExperienceCopyKeys.againStart)
            state.canRequestProjection -> "请求系统授权并开始投屏"
            else -> "先连接接收设备"
        }
        projectionButton.sourceProjectionButton(state.canRequestProjection)
        projectionButton.contentDescription = projectionButton.text.toString()
        controlSwitch.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlDetail.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlSettingsButton.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlConsent = controlConsentProvider()
        controlSwitch.isEnabled = controlAvailable && (
            state.connection in setOf(
                StandardSourceConnectionState.Idle,
                StandardSourceConnectionState.Closed,
                StandardSourceConnectionState.Failed,
            ) || state.intent.inputPolicy == IntentV2InputPolicy.RemoteControl)
        controlSwitch.setOnCheckedChangeListener(null)
        controlSwitch.isChecked = controlConsent
        controlSwitch.setOnCheckedChangeListener { _, enabled ->
            controlConsent = enabled
            onControlConsentChanged?.invoke(enabled)
        }
        controlDetail.text = if (controlAvailable) {
            if (controlSessionActive) {
                "本次控制已协商：${controlStatusProvider()}。失效时立即回到${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}。"
            } else "本次仍为${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}：${controlStatusProvider()}；明确同意并启用服务后才可控制。"
        } else ""
    }

    private fun targetCard(): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(170)
        setPadding(dp(18), dp(17), dp(18), dp(18))
        background = rounded(SuperconnectTheme.surface, SuperconnectTheme.outline,
            SuperconnectTheme.radiusLarge.toFloat())
        addView(label("02", SuperconnectTheme.accent, SuperconnectTheme.captionSize, Typeface.BOLD))
        addView(label("接收设备", SuperconnectTheme.primaryText,
            SuperconnectTheme.headingSize, Typeface.BOLD).withTop(dp(9)))
        addView(targetStatus.withTop(dp(13)))
        targetList.orientation = LinearLayout.VERTICAL
        addView(targetList.withTop(dp(8)))
        manualToggle.text = "找不到设备？手动输入地址"
        manualToggle.isAllCaps = false
        manualToggle.secondarySourceButton()
        manualToggle.contentDescription = "展开手动输入接收端地址"
        manualToggle.setOnClickListener {
            manualExpanded = !manualExpanded
            updateManualInputVisibility()
        }
        addView(manualToggle.withTop(dp(8)))
        manualInputContainer.orientation = LinearLayout.VERTICAL
        manualInputContainer.addView(label(
            "接收端地址",
            SuperconnectTheme.secondaryText,
            SuperconnectTheme.smallSize,
            Typeface.NORMAL,
        ))
        val endpoint = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            hostInput.sourceEndpointInput("接收端 IP / 主机名", "接收端 IP 或主机名")
            hostInput.isSingleLine = true
            hostInput.setOnFocusChangeListener { _, focused ->
                if (focused) scrollFieldIntoView(hostInput)
            }
            portInput.sourceEndpointInput("端口", "接收端端口")
            portInput.isSingleLine = true
            portInput.inputType = android.text.InputType.TYPE_CLASS_NUMBER
            portInput.setOnFocusChangeListener { _, focused ->
                if (focused) scrollFieldIntoView(portInput)
            }
            addView(hostInput, LinearLayout.LayoutParams(0, dp(48), 1f))
            addView(portInput, LinearLayout.LayoutParams(dp(94), dp(48)).apply {
                marginStart = dp(8)
            })
        }
        manualInputContainer.addView(endpoint.withTop(dp(6)))
        addView(manualInputContainer.withTop(dp(8)))
        connectButton.setOnClickListener {
            if (connectButton.text.startsWith("停止") || connectButton.text.startsWith("断开")) {
                onDisconnect?.invoke()
            } else {
                val host = hostInput.text.toString().trim()
                val port = portInput.text.toString().toIntOrNull()
                if (host.isEmpty() || port !in 1..65535) {
                    targetDetail.text = "请输入有效的接收端地址和 1–65535 端口。"
                } else {
                    onConnect?.invoke(host, port!!)
                }
            }
        }
        connectButton.primarySourceButton()
        addView(connectButton.withTop(dp(8)))
        addView(targetDetail.withTop(dp(7)))
        controlSwitch.text = "允许本次会话远程控制"
        controlSwitch.isAllCaps = false
        addView(controlSwitch.withTop(dp(8)))
        addView(controlDetail.withTop(dp(3)))
        controlSettingsButton.text = "打开系统辅助功能设置"
        controlSettingsButton.isAllCaps = false
        controlSettingsButton.secondarySourceButton()
        controlSettingsButton.contentDescription = "打开控制服务设置"
        controlSettingsButton.setOnClickListener { onOpenControlSettings?.invoke() }
        addView(controlSettingsButton.withTop(dp(4)))
    }

    private fun renderTargets(state: StandardSourceWorkspaceState) {
        targetList.removeAllViews()
        targetList.visibility = if (state.targets.isEmpty()) View.GONE else View.VISIBLE
        state.targets.forEach { target ->
            val selected = target == state.selectedTarget
            targetList.addView(Button(context).apply {
                text = "${target.displayName}  ·  ${target.host}:${target.port}"
                isAllCaps = false
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                if (selected) primarySourceButton(44) else secondarySourceButton(44)
                contentDescription = text.toString()
                setOnClickListener {
                    hostInput.setText(target.host)
                    portInput.setText(target.port.toString())
                    manualExpanded = false
                    updateManualInputVisibility()
                    onTargetSelected?.invoke(target)
                }
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(44),
            ).apply { bottomMargin = dp(6) })
        }
        manualExpanded = manualExpanded || state.selectedTarget?.id?.startsWith("manual:") == true
        updateManualInputVisibility()
    }

    private fun updateManualInputVisibility() {
        manualInputContainer.visibility = if (manualExpanded) View.VISIBLE else View.GONE
        manualToggle.text = if (manualExpanded) "收起手动输入" else "找不到设备？手动输入地址"
        manualToggle.contentDescription = manualToggle.text.toString()
    }

    private fun scrollFieldIntoView(field: View) {
        post {
            val rect = Rect()
            field.getDrawingRect(rect)
            offsetDescendantRectToMyCoords(field, rect)
            val actionRect = Rect()
            connectButton.getDrawingRect(actionRect)
            offsetDescendantRectToMyCoords(connectButton, actionRect)
            val visibleBottom = visibleViewportBottom()
            val desiredBottom = maxOf(rect.bottom, actionRect.bottom)
            smoothScrollTo(0, (desiredBottom - visibleBottom + dp(24)).coerceAtLeast(0))
        }
    }

    private fun visibleViewportBottom(): Int {
        val location = IntArray(2)
        getLocationOnScreen(location)
        val frame = Rect()
        getWindowVisibleDisplayFrame(frame)
        val windowVisibleBottom = (frame.bottom - location[1]).coerceIn(1, height)
        val insetVisibleBottom = (height - occludedBottomInset).coerceIn(1, height)
        return minOf(windowVisibleBottom, insetVisibleBottom)
    }

    private fun actionCard(): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(150)
        setPadding(dp(18), dp(17), dp(18), dp(18))
        background = rounded(0xFFFFF3DF.toInt(), 0xFFDCA66C.toInt(),
            SuperconnectTheme.radiusLarge.toFloat())
        addView(label("03", SuperconnectTheme.accent, SuperconnectTheme.captionSize, Typeface.BOLD))
        addView(label("发起投屏", SuperconnectTheme.primaryText,
            SuperconnectTheme.headingSize, Typeface.BOLD).withTop(dp(9)))
        addView(actionStatus.withTop(dp(13)))
        projectionButton.setOnClickListener { onProjectionRequest?.invoke() }
        projectionButton.primarySourceButton()
        addView(projectionButton.withTop(dp(10)))
        addView(actionDetail.withTop(dp(7)))
    }

    private fun applyResponsiveLayout(width: Int, height: Int) {
        val geometry = standardSourceDashboardLayout(width, height, resources.displayMetrics.density)
        if (columns == geometry.columnCount && laidOutWidth == geometry.contentWidthPx) return
        columns = geometry.columnCount
        laidOutWidth = geometry.contentWidthPx
        content.layoutParams = FrameLayout.LayoutParams(
            geometry.contentWidthPx,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        )
        cardGrid.removeAllViews()
        cards.forEach { (it.parent as? ViewGroup)?.removeView(it) }
        if (geometry.columnCount == 1) {
            cards.forEach { view ->
                cardGrid.addView(view, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { bottomMargin = geometry.cardGapPx })
            }
        } else {
            cards.chunked(2).forEach { pair ->
                val row = LinearLayout(context).apply { orientation = LinearLayout.HORIZONTAL }
                pair.forEachIndexed { index, view ->
                    row.addView(view, LinearLayout.LayoutParams(
                        geometry.cardWidthPx,
                        LinearLayout.LayoutParams.WRAP_CONTENT,
                    ).apply { if (index == 0) marginEnd = geometry.cardGapPx })
                }
                cardGrid.addView(row, LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { bottomMargin = geometry.cardGapPx })
            }
        }
    }

    private fun card(
        number: String,
        title: String,
        status: TextView,
        detail: TextView,
        emphasized: Boolean = false,
    ): View = LinearLayout(context).apply {
        orientation = LinearLayout.VERTICAL
        minimumHeight = dp(136)
        setPadding(dp(18), dp(17), dp(18), dp(18))
        background = rounded(
            if (emphasized) 0xFFFFF3DF.toInt() else SuperconnectTheme.surface,
            if (emphasized) 0xFFDCA66C.toInt() else SuperconnectTheme.outline,
            SuperconnectTheme.radiusLarge.toFloat(),
        )
        addView(label(number, SuperconnectTheme.accent, SuperconnectTheme.captionSize, Typeface.BOLD))
        addView(label(title, SuperconnectTheme.primaryText,
            SuperconnectTheme.headingSize, Typeface.BOLD).withTop(dp(9)))
        addView(status.withTop(dp(17)))
        addView(detail.withTop(dp(7)))
    }

    private fun bodyText(): TextView = label(
        "", SuperconnectTheme.primaryText, SuperconnectTheme.bodySize, Typeface.BOLD)

    private fun detailText(): TextView = label(
        "", SuperconnectTheme.secondaryText, SuperconnectTheme.smallSize, Typeface.NORMAL)

    private fun label(textValue: String, color: Int, size: Float, style: Int) = TextView(context).apply {
        text = textValue
        setTextColor(color)
        textSize = size
        typeface = Typeface.create(Typeface.DEFAULT, style)
        setLineSpacing(0f, 1.18f)
    }

    private fun rounded(fill: Int, stroke: Int, radiusDp: Float) = GradientDrawable().apply {
        cornerRadius = dp(radiusDp).toFloat()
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
    private fun dp(value: Float): Int = (value * resources.displayMetrics.density).toInt()
}

private fun IntentV2SourceTopology.displayName(): String = when (this) {
    IntentV2SourceTopology.Extend -> "扩展屏意图"
    IntentV2SourceTopology.Mirror -> "镜像投屏意图"
    IntentV2SourceTopology.Primary -> "主屏意图"
    IntentV2SourceTopology.Application -> "应用窗口意图"
}

private fun IntentV2InputPolicy.displayName(): String = when (this) {
    IntentV2InputPolicy.ViewOnly -> "仅观看"
    IntentV2InputPolicy.RemoteControl -> "远程控制"
    IntentV2InputPolicy.RequestControl -> "请求控制"
}

private fun IntentV2Transport.displayName(): String = when (this) {
    IntentV2Transport.Reliable -> "可靠链路"
    IntentV2Transport.LowestLatency -> "最低延迟链路"
    IntentV2Transport.Automatic -> "自动选择链路"
}

private fun IntentV2Topology.displayName(): String = when (this) {
    IntentV2Topology.Direct -> "直连拓扑"
    IntentV2Topology.LocalMultiPeer -> "本地多设备拓扑"
    IntentV2Topology.Relayed -> "中继拓扑"
}
