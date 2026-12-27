package com.superconnect.receiver

import android.content.Context
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.view.Gravity
import android.view.View
import android.view.WindowInsets
import android.view.ViewGroup.LayoutParams.WRAP_CONTENT
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView

/** Native view owner for the Standard workspace; it does not decide session or permission policy. */
internal class StandardWorkspaceChromeUi(
    private val context: Context,
    private val internalControlOptIn: Boolean,
    private val controlConsentProvider: () -> Boolean,
    private val controlStatusProvider: () -> String,
    private val callbacks: Callbacks,
) {
    internal class Callbacks(
        val onConnect: (String, Int) -> Unit,
        val onDisconnect: () -> Unit,
        val onProjectionRequest: () -> Unit,
        val onTargetSelected: (StandardSourceTarget) -> Unit,
        val onControlConsentChanged: (Boolean) -> Unit,
        val onOpenControlSettings: () -> Unit,
        val onOpenSource: () -> Unit,
        val onOpenReceiver: () -> Unit,
        val onStop: () -> Unit,
    )

    lateinit var dashboard: StandardSourceDashboardView
        private set
    private lateinit var home: StandardDeviceHomeView
    private lateinit var switcher: LinearLayout
    private lateinit var receiverButton: TextView
    private lateinit var sourceButton: TextView
    private var root: FrameLayout? = null
    private var settings: View? = null
    private var attached = false

    fun attach(root: FrameLayout) {
        if (attached) return
        attached = true
        this.root = root
        dashboard = StandardSourceDashboardView(
            context, internalControlOptIn, controlConsentProvider, controlStatusProvider,
        ).apply {
            onConnect = callbacks.onConnect
            onDisconnect = callbacks.onDisconnect
            onProjectionRequest = callbacks.onProjectionRequest
            onTargetSelected = callbacks.onTargetSelected
            onControlConsentChanged = callbacks.onControlConsentChanged
            onOpenControlSettings = callbacks.onOpenControlSettings
        }
        root.addView(dashboard, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        home = StandardDeviceHomeView(
            context,
            callbacks.onOpenSource,
            callbacks.onOpenReceiver,
            callbacks.onStop,
            ::showSettings,
        )
        root.addView(home, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
        switcher = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            setPadding(dp(4), dp(4), dp(4), dp(4))
            background = pill(SuperconnectTheme.surface, SuperconnectTheme.outline, 24f)
            elevation = dp(8).toFloat()
        }
        receiverButton = workspaceButton("接收画面", callbacks.onOpenReceiver)
        sourceButton = workspaceButton("投出本机", callbacks.onOpenSource)
        switcher.addView(receiverButton)
        switcher.addView(sourceButton)
        root.addView(switcher, FrameLayout.LayoutParams(WRAP_CONTENT, WRAP_CONTENT,
            Gravity.TOP or Gravity.CENTER_HORIZONTAL).apply { topMargin = dp(14) })
        switcher.setOnApplyWindowInsetsListener { view, insets ->
            val top = if (android.os.Build.VERSION.SDK_INT >= 30) {
                insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout()).top
            } else {
                @Suppress("DEPRECATION")
                insets.systemWindowInsetTop
            }
            val params = view.layoutParams as FrameLayout.LayoutParams
            if (params.topMargin != top + dp(8)) {
                params.topMargin = top + dp(8)
                view.layoutParams = params
            }
            insets
        }
        switcher.addOnLayoutChangeListener { _, _, _, _, bottom, _, _, _, _ ->
            if (bottom > 0 && dashboard.paddingTop != bottom) dashboard.setPadding(0, bottom, 0, 0)
        }
    }

    fun post(action: () -> Unit) {
        if (attached) dashboard.post(action)
    }

    fun render(state: StandardSourceWorkspaceState, fullscreen: Boolean) {
        if (!attached) return
        dashboard.visibility = if (state.workspace == StandardWorkspace.Source) {
            View.VISIBLE
        } else View.GONE
        home.visibility = if (state.workspace == StandardWorkspace.Home) View.VISIBLE else View.GONE
        home.render(state)
        dashboard.render(state)
        dashboard.showNotificationOption(
            state.workspace == StandardWorkspace.Source &&
                !StandardProjectionNotification.enabled(context),
        ) { StandardProjectionNotification.configure(context) }
        styleButton(receiverButton, state.workspace == StandardWorkspace.Receiver)
        styleButton(sourceButton, state.workspace == StandardWorkspace.Source)
        switcher.visibility = if (state.workspace != StandardWorkspace.Home &&
            receiverWorkspaceSwitcherVisible(
                receiverWorkspaceSelected = state.workspace == StandardWorkspace.Receiver,
                receiverFullscreen = fullscreen,
            )) View.VISIBLE else View.GONE
    }

    fun close() {
        if (!attached) return
        dashboard.onConnect = null
        dashboard.onDisconnect = null
        dashboard.onProjectionRequest = null
        dashboard.onTargetSelected = null
        dashboard.onControlConsentChanged = null
        dashboard.onOpenControlSettings = null
        settings?.let { root?.removeView(it) }
        settings = null
        root = null
        attached = false
    }

    fun showSettings() {
        if (!attached || settings != null) return
        val view = StandardSettingsView(context) { hideSettings() }
        settings = view
        root?.addView(view, FrameLayout.LayoutParams(
            FrameLayout.LayoutParams.MATCH_PARENT,
            FrameLayout.LayoutParams.MATCH_PARENT,
        ))
    }

    fun consumeBackPress(): Boolean {
        if (settings == null) return false
        hideSettings()
        return true
    }

    private fun hideSettings() {
        settings?.let { root?.removeView(it) }
        settings = null
    }

    private fun workspaceButton(label: String, action: () -> Unit): TextView = TextView(context).apply {
        text = label
        textSize = SuperconnectTheme.smallSize
        gravity = Gravity.CENTER
        typeface = Typeface.DEFAULT_BOLD
        setPadding(dp(18), dp(10), dp(18), dp(10))
        setOnClickListener { action() }
    }

    private fun styleButton(button: TextView, selected: Boolean) {
        button.setTextColor(if (selected) SuperconnectTheme.onAccent else SuperconnectTheme.secondaryText)
        button.background = if (selected) pill(SuperconnectTheme.accent,
            SuperconnectTheme.accent, 20f) else pill(0, 0, 20f)
    }

    private fun pill(fill: Int, stroke: Int, radiusDp: Float) = GradientDrawable().apply {
        shape = GradientDrawable.RECTANGLE
        cornerRadius = dp(radiusDp).toFloat()
        setColor(fill)
        if (stroke != 0) setStroke(dp(1), stroke)
    }

    private fun dp(value: Int): Int = (value * context.resources.displayMetrics.density).toInt()
    private fun dp(value: Float): Int = (value * context.resources.displayMetrics.density).toInt()
}

internal fun StandardSourceRecoveryPhase.toWorkspaceConnectionState(): StandardSourceConnectionState = when (this) {
    StandardSourceRecoveryPhase.Idle -> StandardSourceConnectionState.Idle
    StandardSourceRecoveryPhase.Recovering -> StandardSourceConnectionState.Recovering
    StandardSourceRecoveryPhase.Ready -> StandardSourceConnectionState.Ready
    StandardSourceRecoveryPhase.Streaming -> StandardSourceConnectionState.Streaming
    StandardSourceRecoveryPhase.Terminal -> StandardSourceConnectionState.Failed
}

internal fun StandardSourceRecoverySnapshot.toWorkspaceConnectionState(): StandardSourceConnectionState =
    if (phase == StandardSourceRecoveryPhase.Terminal &&
        terminalReason == StandardSourceConnectionTerminal.UserCancelled) {
        StandardSourceConnectionState.Closed
    } else phase.toWorkspaceConnectionState()

internal fun standardSourceWorkspaceAfterDiscovery(
    state: StandardSourceWorkspaceState,
    snapshot: StandardSourceReceiverDiscoverySnapshot,
    discoveredTargets: List<StandardSourceTarget>,
    manualTarget: StandardSourceTarget?,
): StandardSourceWorkspaceState {
    val activeTarget = state.selectedTarget?.takeIf {
        state.connection !in setOf(
            StandardSourceConnectionState.Idle,
            StandardSourceConnectionState.Closed,
            StandardSourceConnectionState.Failed,
        )
    }
    val targets = mergeStandardSourceTargets(discoveredTargets, manualTarget).toMutableList()
    if (activeTarget != null && targets.none {
            StandardSourceTargetEndpointKey(it).value == StandardSourceTargetEndpointKey(activeTarget).value
        }) targets += activeTarget
    val selected = state.selectedTarget?.let { current ->
        targets.firstOrNull {
            StandardSourceTargetEndpointKey(it).value == StandardSourceTargetEndpointKey(current).value
        }
    } ?: activeTarget
    return state.copy(
        discovery = when {
            snapshot.browsing -> StandardTargetDiscoveryState.Searching
            targets.isEmpty() && snapshot.failure == null -> StandardTargetDiscoveryState.NotStarted
            else -> StandardTargetDiscoveryState.Settled
        },
        targets = targets,
        selectedTarget = selected,
        discoveryFailure = snapshot.failure,
    )
}
