package com.superconnect.receiver
import android.app.Activity
import android.app.AlertDialog
import android.content.Context
import android.content.Intent
import android.media.projection.MediaProjectionManager
import android.widget.FrameLayout
/** Standard workspace switcher; one RecoveryOwner survives Activity -> permission -> FGS handoff. */
internal class StandardWorkspaceChrome(private val context: Context,
    private val internalControlOptIn: Boolean = false,
    private val onReceiverChromeVisibilityChanged: (Boolean) -> Unit = {},
) : EditionWorkspaceChrome,
    StandardProjectionStatusObserver {
    private val sourceControl = StandardSourceControlComposition(internalControlOptIn)
    private var state = StandardSourceWorkspaceState.initial(ProductPolicy.sourceWorkspaceProfileV2)
    init { if (internalControlOptIn) state = state.copy(intent = StandardSourceIntentSummary.from(sourceControl.profile())) }
    private var attached = false
    private lateinit var ui: StandardWorkspaceChromeUi
    private var receiverFullscreen = false
    private var sourceOwner: StandardSourceConnectionRecoveryOwner? = null
    private var permissionRequestId = 0L
    private var projectionHandoff = 0L
    private var discoveredTargets = emptyList<StandardSourceTarget>()
    private var manualTarget: StandardSourceTarget? = null
    private var receiverChromeVisible: Boolean? = null
    private val receiverDiscovery = StandardSourceReceiverDiscoveryOwner(
        AndroidStandardSourceReceiverDiscoveryDriver(context, ::log),
    ) { snapshot ->
        if (attached) ui.post { receiveDiscovery(snapshot) }
    }
    override fun attach(root: FrameLayout) {
        if (attached) return
        attached = true
        ui = StandardWorkspaceChromeUi(
            context,
            internalControlOptIn,
            { sourceControl.consented },
            sourceControl::serviceStatus,
            StandardWorkspaceChromeUi.Callbacks(
                ::connectSource,
                ::disconnectSource,
                ::requestProjection,
                ::selectTarget,
                ::setControlConsent,
                { sourceControl.openSettings(context) },
                { select(StandardWorkspace.Source) },
                { select(StandardWorkspace.Receiver) },
                ::stopSourceAndShowHome,
            ),
        )
        ui.attach(root)
        sourceControl.onControlStateChanged = {
            ui.post {
                state = state.copy(intent = StandardSourceIntentSummary.from(sourceControl.profile()))
                render()
            }
        }
        StandardProjectionHandoff.registerObserver(this)?.let { active ->
            state = state.select(StandardWorkspace.Source).copy(screenSource = StandardScreenSourceState.Ready)
            projectionStatus(active)
        }
        StandardProjectionPermissionHandoff.current()?.let { pending ->
            permissionRequestId = pending.id
            sourceOwner = null
            observeSource(pending.recoveryOwner)
            val recovery = pending.recoveryOwner.snapshot()
            state = state.connecting(pending.target).select(StandardWorkspace.Source).copy(
                connection = recovery.toWorkspaceConnectionState(),
            )
        }
        if (permissionRequestId == 0L) {
            permissionRequestId = StandardProjectionPermissionHandoff.currentId() ?: 0L
        }
        receiverDiscovery.start()
        receiverDiscovery.setSourceWorkspaceActive(state.workspace == StandardWorkspace.Source)
        render()
    }

    private fun setControlConsent(enabled: Boolean) {
        sourceControl.updateConsent(enabled, state.connection)?.let {
            state = state.copy(intent = StandardSourceIntentSummary.from(it)) }; render()
    }
    override fun setReceiverFullscreen(fullscreen: Boolean) {
        if (receiverFullscreen == fullscreen) return
        receiverFullscreen = fullscreen
        render()
    }

    override fun consumeBackPress(): Boolean {
        if (ui.consumeBackPress()) return true
        val destination = standardBackDestination(state.workspace) ?: return false
        if (destination == state.workspace) return false
        state = state.select(destination)
        receiverDiscovery.setSourceWorkspaceActive(false)
        render()
        return true
    }

    override fun onActivityResume() {
        if (!sourceSessionActive()) {
            state = state.copy(intent = StandardSourceIntentSummary.from(sourceControl.profile()))
        }
        render()
    }

    private fun connectSource(host: String, port: Int) {
        if (!attached || state.isStopping) return
        val endpoint = standardSourceEndpointFromInput(host, port) ?: run {
            state = state.copy(
                connection = StandardSourceConnectionState.Failed,
                connectionFailure = "请输入有效的接收端 IP 或主机名",
            )
            render()
            return
        }
        val normalizedHost = endpoint.host
        disconnectSource(resetControlConsent = false)
        if (state.isStopping) return
        if (StandardSourceRecoveryDrain.hasOwner()) {
            state = state.copy(
                connection = StandardSourceConnectionState.Recovering,
                connectionFailure = "上一连接正在安全退出，请稍后重试",
            )
            render()
            return
        }
        val target = StandardSourceTarget(
            "manual:$normalizedHost:$port", "$normalizedHost:$port", normalizedHost, port)
        manualTarget = target
        state = state.connecting(target).copy(
            targets = mergeStandardSourceTargets(discoveredTargets, manualTarget),
            selectedTarget = target,
        )
        render()
        val store = SecretStore(context)
        val owner = try {
            StandardSourceConnectionRecoveryOwner(
                endpoint = endpoint,
                platform = AndroidStandardSourceConnectionPlatform(context, endpoint, ::log),
                createSession = { transport ->
                    lateinit var session: StandardSourceSessionDriver
                    session = StandardSourceSessionDriver(
                        localPeerId = DeviceInfo.peerId(context), deviceName = DeviceInfo.deviceName(),
                        endpoint = endpoint, sourceProfile = sourceControl.profile(),
                        inputControl = StandardSourceInputControlPort(sourceControl.bridge::dispatch, sourceControl.bridge::reset),
                        store = store, transport = transport, log = ::log,
                    )
                    sourceControl.bridge.bindSessionInvalidation(session::revokeControl)
                    session
                },
                log = ::log,
            )
        } catch (error: Throwable) {
            state = state.copy(
                connection = StandardSourceConnectionState.Failed,
                connectionFailure = error.message ?: "源恢复初始化失败",
            )
            render()
            return
        }
        if (!StandardSourceRecoveryDrain.claim(owner)) {
            StandardSourceRecoveryDrain.discard(owner)
            state = state.copy(
                connection = StandardSourceConnectionState.Recovering,
                connectionFailure = "已有投屏连接正在运行或退出",
            )
            render()
            return
        }
        sourceOwner = owner
        observeSource(owner)
        owner.start()
    }

    private fun observeSource(owner: StandardSourceConnectionRecoveryOwner) {
        owner.onSnapshot = { snapshot -> ui.post {
            val permissionOwner = StandardProjectionPermissionHandoff.current()?.recoveryOwner
            if (attached && (sourceOwner === owner || permissionOwner === owner)) {
                val connection = snapshot.toWorkspaceConnectionState()
                state = state.copy(
                    connection = connection,
                    connectionFailure = snapshot.detail.takeUnless {
                        connection == StandardSourceConnectionState.Closed },
                    failureClass = (snapshot.session?.failureClass ?:
                        snapshot.recoveryFailure?.toSourceSessionFailure()).takeUnless {
                            connection == StandardSourceConnectionState.Closed },
                )
                if (snapshot.phase == StandardSourceRecoveryPhase.Terminal &&
                    permissionOwner === owner && permissionRequestId != 0L) {
                    // Android still owes this Activity one untagged consent result. Keep its ID
                    // until onActivityResult consumes the cancellation, including after rotation.
                    StandardProjectionPermissionHandoff.cancel(permissionRequestId)?.let(
                        StandardSourceRecoveryDrain::submit)
                    sourceOwner = null
                }
                render()
            }
        } }
    }

    private fun disconnectSource(resetControlConsent: Boolean = true) {
        stopProjection("explicit disconnect")
        val owned = sourceOwner
        sourceOwner = null
        owned?.let(StandardProjectionHandoff::stopBeforeService)
        if (resetControlConsent) {
            resetSourceControl()
        }
        // A rebuilt Activity may not have the handoff ID. Read the process owner after Stop.
        state = if (StandardProjectionHandoff.currentStatus()?.phase == StandardProjectionPhase.Stopping) {
            state.stopping()
        } else state.disconnected()
        render()
    }

    @Suppress("DEPRECATION")
    private fun requestProjection() {
        if (!attached) return
        val activity = context as? Activity ?: return projectionFailed("当前窗口无法请求系统授权")
        val owner = sourceOwner ?: return projectionFailed("请先建立控制连接")
        if (!state.canRequestProjection || owner.snapshot().phase != StandardSourceRecoveryPhase.Ready ||
            permissionRequestId != 0L || projectionHandoff != 0L) return
        val manager = context.getSystemService(Context.MEDIA_PROJECTION_SERVICE)
            as? MediaProjectionManager ?: return projectionFailed("系统不支持屏幕共享")
        val target = state.selectedTarget ?: return projectionFailed("请先选择接收端")
        val claim = runCatching {
            StandardProjectionPermissionHandoff.publish(owner, target)
        }.getOrElse {
            return projectionFailed("已有系统投屏授权请求正在进行")
        }
        sourceOwner = null
        permissionRequestId = claim.id
        try {
            if (sourceControl.negotiated) {
                activity.startActivityForResult(sourceControl.projectionIntent(manager), PROJECTION_REQUEST)
            } else activity.startActivityForResult(manager.createScreenCaptureIntent(), PROJECTION_REQUEST)
        } catch (error: Throwable) {
            permissionRequestId = 0
            StandardProjectionPermissionHandoff.abortBeforeLaunch(claim.id)?.let {
                sourceOwner = it
            }
            projectionFailed(error.message ?: "无法打开系统授权")
        }
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != PROJECTION_REQUEST) return false
        if (!attached) return true
        val requestId = permissionRequestId
        permissionRequestId = 0
        val (matched, owner) = if (requestId != 0L) {
            StandardProjectionPermissionHandoff.consumeResult(requestId)
        } else false to null
        if (!matched) return true
        if (owner == null) return true
        val phase = owner.snapshot().phase
        if (state.workspace != StandardWorkspace.Source || resultCode != Activity.RESULT_OK ||
            data == null || phase !in setOf(
                StandardSourceRecoveryPhase.Ready, StandardSourceRecoveryPhase.Recovering,
            )) {
            if (state.workspace == StandardWorkspace.Source &&
                phase in setOf(StandardSourceRecoveryPhase.Ready, StandardSourceRecoveryPhase.Recovering) &&
                StandardSourceRecoveryDrain.isCurrent(owner)) {
                // The permission Activity consumed only its one-use claim. Keep the still-Ready
                // authenticated owner for a genuine second system prompt; do not reuse its token.
                sourceOwner = owner
                state = state.copy(
                    connection = phase.toWorkspaceConnectionState(),
                    screenSource = StandardScreenSourceState.PermissionDenied,
                    connectionFailure = "本次共享未开始，可再次请求系统授权",
                    failureClass = null,
                )
            } else {
                StandardSourceRecoveryDrain.submit(owner)
                state = state.copy(
                    connection = phase.toWorkspaceConnectionState(),
                    screenSource = StandardScreenSourceState.PermissionDenied,
                    connectionFailure = "本次操作未完成，请重新连接",
                    failureClass = null,
                )
            }
            render()
            return true
        }
        state = state.copy(screenSource = StandardScreenSourceState.Ready)
        render()
        val id = StandardMediaProjectionService.launch(context, StandardProjectionRequest(
            resultCode, data, owner,
        ))
        if (id == null) {
            sourceOwner = null
            projectionFailed("前台投屏服务启动失败")
        } else {
            projectionHandoff = id
            sourceOwner = null
        }
        return true
    }

    override fun onProjectionStatus(status: StandardProjectionStatus) {
        ui.post {
            if (attached && sourceOwner == null && StandardProjectionPermissionHandoff.current() == null &&
                StandardProjectionHandoff.accepts(this, status)) projectionStatus(status)
        }
    }

    private fun projectionStatus(status: StandardProjectionStatus) {
        state = when (status.phase) {
            StandardProjectionPhase.Starting -> state.copy(
                screenSource = StandardScreenSourceState.Ready,
                connection = StandardSourceConnectionState.Negotiating, connectionFailure = null)
            StandardProjectionPhase.Recovering -> state.copy(
                connection = StandardSourceConnectionState.Recovering, connectionFailure = null)
            StandardProjectionPhase.Streaming -> state.copy(
                connection = StandardSourceConnectionState.Streaming, connectionFailure = null)
            StandardProjectionPhase.Stopping -> state.stopping()
            StandardProjectionPhase.Stopped -> state.disconnected()
            StandardProjectionPhase.Failed -> state.copy(
                screenSource = StandardScreenSourceState.PermissionNotRequested,
                connection = StandardSourceConnectionState.Failed,
                connectionFailure = status.detail ?: "投屏失败",
                failureClass = null)
        }
        if (status.phase in setOf(StandardProjectionPhase.Stopped, StandardProjectionPhase.Failed)) {
            projectionHandoff = 0
            sourceOwner = null
        }
        render()
    }
    private fun projectionFailed(reason: String) {
        state = state.copy(connection = StandardSourceConnectionState.Failed,
            connectionFailure = reason, failureClass = null)
        render()
    }

    override fun onActivityStop() = Unit
    override fun close(finishing: Boolean) {
        if (attached) ui.close()
        attached = false
        sourceControl.onControlStateChanged = null
        StandardProjectionHandoff.unregisterObserver(this)
        if (finishing) {
            disconnectSource()
            sourceControl.close()
        } else if (!StandardProjectionHandoff.hasCurrent() && !StandardProjectionPermissionHandoff.hasCurrent()) {
            sourceControl.reset()
            sourceControl.close()
            val owned = sourceOwner
            sourceOwner = null
            owned?.let(StandardSourceRecoveryDrain::submit)
        }
        receiverDiscovery.close()
    }

    private fun select(workspace: StandardWorkspace) {
        if (!attached) return
        if (!state.isStopping && standardWorkspaceNeedsStopConfirmation(
                state.workspace, workspace, sourceSessionActive())) {
            AlertDialog.Builder(context)
                .setTitle("停止当前投屏？")
                .setMessage("切换到接收画面会停止当前投屏并断开连接。")
                .setNegativeButton("取消", null)
                .setPositiveButton("停止并切换") { _, _ -> selectNow(workspace) }
                .show()
            return
        }
        selectNow(workspace)
    }

    private fun selectNow(workspace: StandardWorkspace) {
        if (workspace == StandardWorkspace.Receiver) {
            disconnectSource()
        }
        state = state.select(workspace)
        receiverDiscovery.setSourceWorkspaceActive(workspace == StandardWorkspace.Source)
        render()
    }

    private fun stopSourceAndShowHome() {
        disconnectSource()
        state = state.select(StandardWorkspace.Home)
        receiverDiscovery.setSourceWorkspaceActive(false)
        render()
    }

    private fun sourceSessionActive(): Boolean =
        sourceOwner != null || permissionRequestId != 0L || projectionHandoff != 0L ||
            StandardProjectionHandoff.hasCurrent() || state.connection in setOf(
            StandardSourceConnectionState.Dialing,
            StandardSourceConnectionState.Authenticating,
            StandardSourceConnectionState.Negotiating,
            StandardSourceConnectionState.Recovering,
            StandardSourceConnectionState.Ready,
            StandardSourceConnectionState.Streaming,
        )

    private fun selectTarget(target: StandardSourceTarget) {
        state = state.copy(selectedTarget = target, discoveryFailure = null)
        render()
    }

    private fun receiveDiscovery(snapshot: StandardSourceReceiverDiscoverySnapshot) {
        discoveredTargets = snapshot.targets
        state = standardSourceWorkspaceAfterDiscovery(state, snapshot, discoveredTargets, manualTarget)
        render()
    }

    private fun render() {
        if (!attached) return
        val nextReceiverChromeVisible = state.workspace == StandardWorkspace.Receiver
        if (receiverChromeVisible != nextReceiverChromeVisible) {
            receiverChromeVisible = nextReceiverChromeVisible
            onReceiverChromeVisibilityChanged(nextReceiverChromeVisible)
        }
        ui.render(state, receiverFullscreen)
    }

    private fun log(value: String) = android.util.Log.i("SCStandardSource", value)

    private fun stopProjection(reason: String) {
        if (permissionRequestId != 0L) {
            StandardProjectionPermissionHandoff.cancel(permissionRequestId)?.let(
                StandardProjectionHandoff::stopBeforeService)
        }
        projectionHandoff = 0
        StandardMediaProjectionService.stop(context, reason)
    }

    private fun resetSourceControl() { sourceControl.reset(); state = state.copy(
        intent = StandardSourceIntentSummary.from(sourceControl.profile())) }

    companion object {
        @JvmField val compositionMarker = "sc_android_standard_source_workspace_v1"
        private const val PROJECTION_REQUEST = 0x5c31
    }
}
