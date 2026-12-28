package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.graphics.Rect
import android.os.Build
import android.text.InputType
import android.view.Gravity
import android.view.View
import android.view.ViewGroup
import android.view.WindowInsets
import android.widget.FrameLayout
import android.view.inputmethod.EditorInfo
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
    private val headline = label("选择设备开始投屏", SuperconnectTheme.primaryText,
        SuperconnectTheme.titleSize, Typeface.BOLD)
    private val cardGrid = LinearLayout(context)
    private val notificationsButton = Button(context)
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
    private var currentState: StandardSourceWorkspaceState? = null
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
        clipToPadding = true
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
        content.setPadding(0, dp(12), 0, dp(30))
        stage.addView(content, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL,
        ))

        headline.accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        if (Build.VERSION.SDK_INT >= 28) headline.isAccessibilityHeading = true
        content.addView(headline)
        notice.apply {
            setPadding(dp(14), dp(10), dp(14), dp(10))
            background = rounded(SuperconnectTheme.surface, SuperconnectTheme.accent, 14f)
        }
        content.addView(notice.withTop(dp(18)))

        cardGrid.orientation = LinearLayout.VERTICAL
        content.addView(cardGrid.withTop(dp(18)))
        cards = listOf(
            targetCard(),
            actionCard(),
        )

        addOnLayoutChangeListener { _, left, _, right, bottom, _, _, _, oldBottom ->
            val width = right - left
            val height = bottom.coerceAtLeast(oldBottom).coerceAtLeast(1)
            if (width > 0) applyResponsiveLayout(width, height)
        }
    }

    fun render(state: StandardSourceWorkspaceState) {
        val previous = currentState
        currentState = state
        headline.text = when {
            state.isStopping -> "正在停止"
            state.connection == StandardSourceConnectionState.Streaming -> "正在共享画面"
            state.connection == StandardSourceConnectionState.Recovering -> "正在恢复连接"
            state.canRequestProjection -> "准备开始投屏"
            !state.connection.canSelectTarget -> "正在准备投屏"
            else -> "选择设备开始投屏"
        }
        screenDetail.text = state.screenDetail
        val selectable = state.connection.canSelectTarget
        val discovered = state.discoveredTargets
        // Only restore from an actual selected target, never from a discovery refresh while editing.
        if (previous == null) state.selectedTarget?.let(::fillEndpoint)
        if (previous == null || previous.targets != state.targets || previous.selectedTarget != state.selectedTarget ||
            previous.connection.canSelectTarget != selectable) {
            renderTargets(state, discovered)
        }
        manualToggle.visibility = if (selectable) View.VISIBLE else View.GONE
        updateManualInputVisibility()
        connectButton.text = when (state.connection) {
            StandardSourceConnectionState.Idle,
            StandardSourceConnectionState.Closed -> "连接设备"
            StandardSourceConnectionState.Failed -> "重新连接"
            StandardSourceConnectionState.Streaming -> "停止共享并断开"
            StandardSourceConnectionState.Stopping -> "正在停止"
            else -> receiverExperienceCopy(ReceiverExperienceCopyKeys.disconnect)
        }
        connectButton.sourceConnectionButton(state.connection)
        connectButton.isEnabled = !state.isStopping
        connectButton.contentDescription = connectButton.text.toString()
        val controlSessionActive = state.intent.inputPolicy == IntentV2InputPolicy.RemoteControl &&
            state.connection in setOf(
                StandardSourceConnectionState.Ready,
                StandardSourceConnectionState.Streaming,
            )
        notice.text = when {
            state.isStopping -> "正在停止，请稍候"
            controlSessionActive ->
                "远程控制已开启  ·  本次会话"
            state.connection == StandardSourceConnectionState.Streaming ->
                "正在投屏  ·  ${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}"
            state.screenSource == StandardScreenSourceState.Ready ->
                "已允许共享  ·  ${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}"
            controlAvailable -> "${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}  ·  连接后可开启控制"
            else -> "${receiverExperienceCopy(ReceiverExperienceCopyKeys.viewOnly)}  ·  需要系统屏幕共享确认"
        }
        targetStatus.text = state.connection.toSourceTargetStatus(state.discoveryStatus(discovered.size))
        targetDetail.text = state.targetDetail(manualExpanded)
        actionStatus.text = state.actionStatus
        actionDetail.text = if (state.isStopping) "" else when (state.interactionPolicy) {
            StandardInteractionPolicy.AwaitingTarget ->
                "先连接接收设备，再开始投屏。"
            StandardInteractionPolicy.ViewOnly -> if (controlSessionActive) {
                "可随时撤销本次会话的控制权限。"
            } else "当前仅支持查看，不会请求或启用远程控制。"
        }
        projectionButton.visibility = if (state.canRequestProjection) View.VISIBLE else View.GONE
        projectionButton.isEnabled = state.canRequestProjection
        projectionButton.text = when {
            state.connection == StandardSourceConnectionState.Streaming -> "正在投屏"
            state.connection == StandardSourceConnectionState.Recovering -> "正在恢复连接"
            state.projectionAction == StandardProjectionAction.Ready -> "正在准备画面"
            state.screenSource == StandardScreenSourceState.PermissionDenied && state.canRequestProjection ->
                receiverExperienceCopy(ReceiverExperienceCopyKeys.againStart)
            state.canRequestProjection -> "授权并开始投屏"
            else -> "先连接接收设备"
        }
        projectionButton.sourceProjectionButton(state.canRequestProjection)
        if (state.canRequestProjection && previous?.canRequestProjection != true) {
            projectionButton.post {
                if (projectionButton.isShown) projectionButton.requestRectangleOnScreen(
                    Rect(0, 0, projectionButton.width, projectionButton.height), true)
            }
        }
        projectionButton.contentDescription = projectionButton.text.toString()
        controlSwitch.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlDetail.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlSettingsButton.visibility = if (controlAvailable) View.VISIBLE else View.GONE
        controlConsent = controlConsentProvider()
        controlSwitch.isEnabled = controlAvailable && (
            selectable || state.intent.inputPolicy == IntentV2InputPolicy.RemoteControl)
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
        addView(label("01", SuperconnectTheme.accent, SuperconnectTheme.captionSize, Typeface.BOLD))
        addView(label("接收设备", SuperconnectTheme.primaryText,
            SuperconnectTheme.headingSize, Typeface.BOLD).withTop(dp(9)))
        addView(targetStatus.withTop(dp(13)))
        targetList.orientation = LinearLayout.VERTICAL
        addView(targetList.withTop(dp(8)))
        manualToggle.secondarySourceButton()
        manualToggle.setOnClickListener {
            if (currentState?.connection?.canSelectTarget != true) return@setOnClickListener
            manualExpanded = !manualExpanded
            currentState?.let(::render)
        }
        addView(manualToggle.withTop(dp(8)))
        manualInputContainer.orientation = LinearLayout.VERTICAL
        manualInputContainer.addView(label(
            "接收端地址 · 端口可留空，默认 $DEFAULT_SOURCE_PORT",
            SuperconnectTheme.secondaryText,
            SuperconnectTheme.smallSize,
            Typeface.NORMAL,
        ))
        val endpoint = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            hostInput.sourceEndpointInput("接收端 IP / 主机名", "接收端 IP 或主机名")
            hostInput.inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_VARIATION_URI or
                InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS
            hostInput.isSingleLine = true
            hostInput.imeOptions = EditorInfo.IME_ACTION_NEXT
            hostInput.setOnFocusChangeListener { _, focused ->
                if (focused) scrollFieldIntoView(hostInput)
            }
            portInput.sourceEndpointInput("端口", "接收端端口")
            portInput.inputType = InputType.TYPE_CLASS_NUMBER
            portInput.isSingleLine = true
            portInput.imeOptions = EditorInfo.IME_ACTION_DONE
            portInput.setOnEditorActionListener { _, action, _ ->
                if (action != EditorInfo.IME_ACTION_DONE) false else {
                    submitEndpoint()
                    true
                }
            }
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
        manualInputContainer.addView(detailText().apply {
            text = "可直接粘贴地址和端口，例如 192.168.1.2:8888 或 [IPv6]:端口。"
        })
        connectButton.setOnClickListener { submitEndpoint() }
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

    private fun fillEndpoint(target: StandardSourceTarget) {
        hostInput.setText(target.host)
        portInput.setText(target.port.takeUnless { it == DEFAULT_SOURCE_PORT }?.toString().orEmpty())
        hostInput.error = null
        portInput.error = null
    }

    private fun submitEndpoint() {
        val state = currentState ?: return
        if (!state.connection.canSelectTarget) {
            onDisconnect?.invoke()
            return
        }
        if (!manualExpanded && state.selectedTarget == null) {
            manualToggle.performClick()
            hostInput.requestFocus()
            return
        }
        when (val parsed = state.parseTarget(manualExpanded, hostInput.text.toString(), portInput.text.toString())) {
            is StandardSourceEndpointInput.Valid -> {
                hideEndpointKeyboard()
                onConnect?.invoke(parsed.endpoint.host, parsed.endpoint.port)
            }
            is StandardSourceEndpointInput.Problem -> {
                manualExpanded = true
                updateManualInputVisibility()
                val field = if (parsed.focusPort) portInput else hostInput
                field.requestFocus()
                field.error = parsed.message
                scrollFieldIntoView(field)
            }
        }
    }

    private fun renderTargets(state: StandardSourceWorkspaceState, targets: List<StandardSourceTarget>) {
        targetList.removeAllViews()
        if (!state.connection.canSelectTarget || targets.isEmpty()) {
            targetList.visibility = View.GONE
            return
        }
        targetList.visibility = View.VISIBLE
        targets.forEach { target ->
            targetList.addView(Button(context).apply {
                text = target.dashboardLabel
                isAllCaps = false
                gravity = Gravity.START or Gravity.CENTER_VERTICAL
                if (target == state.selectedTarget) primarySourceButton() else secondarySourceButton()
                contentDescription = text.toString()
                setOnClickListener {
                    if (currentState?.connection?.canSelectTarget != true) return@setOnClickListener
                    fillEndpoint(target)
                    manualExpanded = false
                    updateManualInputVisibility()
                    onTargetSelected?.invoke(target)
                }
            }, LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { bottomMargin = dp(6) })
        }
    }

    private fun updateManualInputVisibility() {
        val visible = manualExpanded && currentState?.connection?.canSelectTarget == true
        if (!visible && manualInputContainer.visibility == View.VISIBLE) hideEndpointKeyboard()
        manualInputContainer.visibility = if (visible) View.VISIBLE else View.GONE
        manualToggle.text = if (visible) "收起手动输入" else "找不到设备？手动输入地址"
        manualToggle.contentDescription = manualToggle.text.toString()
    }

    private fun hideEndpointKeyboard() {
        val field = manualInputContainer.findFocus() ?: return
        field.clearFocus()
        context.getSystemService(android.view.inputmethod.InputMethodManager::class.java)
            ?.hideSoftInputFromWindow(field.windowToken, 0)
    }

    private fun scrollFieldIntoView(field: View) {
        post {
            if (!field.isShown || !field.hasFocus()) return@post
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
        background = rounded(SuperconnectTheme.surface, SuperconnectTheme.outline,
            SuperconnectTheme.radiusLarge.toFloat())
        addView(label("02", SuperconnectTheme.accent, SuperconnectTheme.captionSize, Typeface.BOLD))
        addView(label("发起投屏", SuperconnectTheme.primaryText,
            SuperconnectTheme.headingSize, Typeface.BOLD).withTop(dp(9)))
        addView(actionStatus.withTop(dp(13)))
        addView(screenDetail.withTop(dp(6)))
        projectionButton.setOnClickListener { onProjectionRequest?.invoke() }
        projectionButton.primarySourceButton()
        addView(projectionButton.withTop(dp(10)))
        addView(actionDetail.withTop(dp(7)))
        notificationsButton.text = "允许在通知栏显示停止共享按钮"
        notificationsButton.secondarySourceButton()
        addView(notificationsButton.withTop(dp(10)))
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

    fun showNotificationOption(visible: Boolean, configure: () -> Unit) {
        notificationsButton.visibility = if (visible) View.VISIBLE else View.GONE
        notificationsButton.setOnClickListener { configure() }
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

    private fun dp(value: Int): Int = (value * resources.displayMetrics.density).toInt()
    private fun dp(value: Float): Int = (value * resources.displayMetrics.density).toInt()
}

private fun <T : View> T.withTop(margin: Int): T = apply {
    layoutParams = LinearLayout.LayoutParams(
        LinearLayout.LayoutParams.MATCH_PARENT,
        LinearLayout.LayoutParams.WRAP_CONTENT,
    ).apply { topMargin = margin }
}
