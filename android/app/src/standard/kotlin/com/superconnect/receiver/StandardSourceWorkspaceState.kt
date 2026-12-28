package com.superconnect.receiver

/** Typed Standard-product workspace. */
internal enum class StandardWorkspace { Home, Receiver, Source }

internal enum class StandardScreenSourceState {
    PermissionNotRequested,
    PermissionDenied,
    Ready,
}

internal enum class StandardTargetDiscoveryState { NotStarted, Searching, Settled }

internal enum class StandardProjectionAction { AwaitingPermission, AwaitingTarget, Ready }

internal enum class StandardInteractionPolicy { AwaitingTarget, ViewOnly }

internal enum class StandardSourceConnectionState {
    Idle, Dialing, Authenticating, Negotiating, Recovering, Ready, Streaming, Stopping, Closed, Failed;

    val canSelectTarget: Boolean get() = this == Idle || this == Closed || this == Failed
}

internal fun StandardSourceConnectionState.toSourceTargetStatus(discoveryStatus: String): String =
    when (this) {
        StandardSourceConnectionState.Idle -> discoveryStatus
        StandardSourceConnectionState.Dialing -> "正在连接设备"
        StandardSourceConnectionState.Authenticating -> "正在验证连接"
        StandardSourceConnectionState.Negotiating -> "正在准备投屏"
        StandardSourceConnectionState.Recovering -> "正在恢复连接"
        StandardSourceConnectionState.Ready -> "已连接，等待投屏"
        StandardSourceConnectionState.Streaming -> "正在投屏"
        StandardSourceConnectionState.Stopping -> "正在停止"
        StandardSourceConnectionState.Closed -> "已停止"
        StandardSourceConnectionState.Failed -> "连接失败"
    }

internal enum class StandardSourceSessionPhase {
    Idle, Dialing, Authenticating, Negotiating, Ready, Streaming, Closed, Failed,
}

/** Typed recovery classification; UI text is never used to decide retry policy. */
internal enum class StandardSourceSessionFailure {
    Network, Timeout, AuthenticationRejected, ProtocolIncompatible, UserCancelled,
}

internal data class StandardSourceSessionSnapshot(
    val generation: Long,
    val phase: StandardSourceSessionPhase,
    val peerId: String?,
    val peerFrameMetaVersion: Int?,
    val failure: String?,
    val receiverProgressDiagnostic: StandardSourceReceiverProgressSnapshot =
        StandardSourceReceiverProgressSnapshot.Empty,
    val failureClass: StandardSourceSessionFailure? = null,
) {
    /** Ready permits asking the user; it is deliberately not itself a MediaProjection grant. */
    val canRequestProjection: Boolean get() = phase == StandardSourceSessionPhase.Ready
}

internal data class StandardSourceTarget(
    val id: String,
    val displayName: String,
    val host: String,
    val port: Int,
) {
    val dashboardLabel: String get() {
        val address = if (':' in host && !host.startsWith('[')) "[$host]:$port" else "$host:$port"
        return if (id.startsWith("manual:") || displayName == address) address else "$displayName  ·  $address"
    }
}

/** A UI projection of an existing six-axis product profile, not a negotiation reducer. */
internal data class StandardSourceIntentSummary(
    val localRole: IntentV2Role,
    val projection: IntentV2SourceTopology,
    val sinkPresentation: IntentV2SinkPresentation,
    val inputPolicy: IntentV2InputPolicy,
    val transport: IntentV2Transport,
    val topology: IntentV2Topology,
) {
    companion object {
        fun from(profile: ProductCapabilityProfileV2): StandardSourceIntentSummary {
            val axes = profile.axes
            return StandardSourceIntentSummary(
                localRole = axes.localRoleBits.requireSingle(
                    IntentV2Bits.ROLE_SOURCE to IntentV2Role.Source,
                    IntentV2Bits.ROLE_SINK to IntentV2Role.Sink,
                    IntentV2Bits.ROLE_RELAY to IntentV2Role.Relay,
                ),
                projection = axes.sourceTopologyBits.requireSingle(
                    IntentV2Bits.SOURCE_EXTEND to IntentV2SourceTopology.Extend,
                    IntentV2Bits.SOURCE_MIRROR to IntentV2SourceTopology.Mirror,
                    IntentV2Bits.SOURCE_PRIMARY to IntentV2SourceTopology.Primary,
                    IntentV2Bits.SOURCE_APPLICATION to IntentV2SourceTopology.Application,
                ),
                sinkPresentation = axes.sinkPresentationBits.requireSingle(
                    IntentV2Bits.SINK_WINDOWED to IntentV2SinkPresentation.Windowed,
                    IntentV2Bits.SINK_FULLSCREEN to IntentV2SinkPresentation.Fullscreen,
                    IntentV2Bits.SINK_PICTURE_IN_PICTURE to IntentV2SinkPresentation.PictureInPicture,
                ),
                inputPolicy = axes.inputPolicyBits.requireSingle(
                    IntentV2Bits.INPUT_VIEW_ONLY to IntentV2InputPolicy.ViewOnly,
                    IntentV2Bits.INPUT_REMOTE_CONTROL to IntentV2InputPolicy.RemoteControl,
                    IntentV2Bits.INPUT_REQUEST_CONTROL to IntentV2InputPolicy.RequestControl,
                ),
                transport = axes.transportPreferenceBits.requireSingle(
                    IntentV2Bits.TRANSPORT_RELIABLE to IntentV2Transport.Reliable,
                    IntentV2Bits.TRANSPORT_LOWEST_LATENCY to IntentV2Transport.LowestLatency,
                    IntentV2Bits.TRANSPORT_AUTOMATIC to IntentV2Transport.Automatic,
                ),
                topology = axes.topologyBits.requireSingle(
                    IntentV2Bits.TOPOLOGY_DIRECT to IntentV2Topology.Direct,
                    IntentV2Bits.TOPOLOGY_LOCAL_MULTI_PEER to IntentV2Topology.LocalMultiPeer,
                    IntentV2Bits.TOPOLOGY_RELAYED to IntentV2Topology.Relayed,
                ),
            )
        }
    }
}

internal data class StandardSourceWorkspaceState(
    val workspace: StandardWorkspace,
    val screenSource: StandardScreenSourceState,
    val discovery: StandardTargetDiscoveryState,
    val targets: List<StandardSourceTarget>,
    val selectedTarget: StandardSourceTarget?,
    val intent: StandardSourceIntentSummary,
    val connection: StandardSourceConnectionState,
    val discoveryFailure: String? = null,
    val connectionFailure: String? = null,
    val failureClass: StandardSourceSessionFailure? = null,
) {
    val discoveredTargets: List<StandardSourceTarget>
        get() = targets.filterNot { it.id.startsWith("manual:") }

    fun discoveryStatus(count: Int): String = when (discovery) {
        StandardTargetDiscoveryState.NotStarted -> "准备查找附近设备"
        StandardTargetDiscoveryState.Searching -> "正在查找附近设备"
        StandardTargetDiscoveryState.Settled -> "发现 $count 台附近设备"
    }

    fun targetDetail(editing: Boolean): String {
        if (isStopping) return "正在断开连接，请稍候。"
        val failure = standardSourceFailurePresentation(failureClass, connectionFailure)
        if (failure != null) return "${failure.message} · 下一步：${failure.primaryAction}"
        if (selectedTarget != null && !(connection.canSelectTarget && editing)) {
            return "目标：${selectedTarget.dashboardLabel}"
        }
        if (screenSource == StandardScreenSourceState.Ready && !connection.canSelectTarget) {
            return "可随时停止本次共享。"
        }
        if (!connection.canSelectTarget) return "正在准备会话。"
        return if (discoveryFailure != null) "附近设备搜索不可用，可手动输入接收端地址。"
        else "可选择附近设备，或输入接收端地址。"
    }

    val isStopping: Boolean get() = connection == StandardSourceConnectionState.Stopping

    val actionStatus: String get() = when {
        isStopping -> "正在停止"
        connection == StandardSourceConnectionState.Streaming -> "共享中"
        connection == StandardSourceConnectionState.Recovering -> "正在恢复连接"
        projectionAction == StandardProjectionAction.Ready -> "正在准备画面"
        canRequestProjection -> "已连接，可开始投屏"
        else -> "等待连接接收设备"
    }

    val projectionAction: StandardProjectionAction
        get() = when {
            screenSource == StandardScreenSourceState.Ready -> StandardProjectionAction.Ready
            selectedTarget != null && connection == StandardSourceConnectionState.Ready ->
                StandardProjectionAction.AwaitingPermission
            else -> StandardProjectionAction.AwaitingTarget
        }

    val screenDetail: String get() = if (isStopping) "停止完成后可重新连接。" else when (screenSource) {
        StandardScreenSourceState.PermissionDenied -> "本次未开始共享，可再次请求系统授权。"
        StandardScreenSourceState.PermissionNotRequested -> "开始投屏时，Android 会请求本次共享授权。"
        StandardScreenSourceState.Ready -> when (connection) {
            StandardSourceConnectionState.Streaming -> "正在共享所选画面，可随时停止投屏。"
            StandardSourceConnectionState.Recovering -> "连接中断，正在尝试恢复投屏。"
            else -> "已获得本次共享授权，正在准备画面。"
        }
    }

    val interactionPolicy: StandardInteractionPolicy
        get() = if (selectedTarget == null && screenSource != StandardScreenSourceState.Ready) {
            StandardInteractionPolicy.AwaitingTarget
        } else {
            StandardInteractionPolicy.ViewOnly
        }

    /** Control-plane Ready permits an explicit consent request, never implicit capture. */
    val canRequestProjection: Boolean get() =
        workspace == StandardWorkspace.Source && projectionAction == StandardProjectionAction.AwaitingPermission

    fun select(next: StandardWorkspace): StandardSourceWorkspaceState = copy(workspace = next)

    fun stopping(): StandardSourceWorkspaceState = copy(
        connection = StandardSourceConnectionState.Stopping,
        connectionFailure = null,
        failureClass = null,
    )

    fun disconnected(): StandardSourceWorkspaceState = copy(
        screenSource = StandardScreenSourceState.PermissionNotRequested,
        connection = StandardSourceConnectionState.Closed,
        connectionFailure = null,
        failureClass = null,
    )

    fun connecting(target: StandardSourceTarget): StandardSourceWorkspaceState = copy(
        discovery = StandardTargetDiscoveryState.Settled,
        targets = listOf(target),
        selectedTarget = target,
        connection = StandardSourceConnectionState.Dialing,
        connectionFailure = null,
        failureClass = null,
    )

    fun observe(snapshot: StandardSourceSessionSnapshot): StandardSourceWorkspaceState = copy(
        connection = when (snapshot.phase) {
            StandardSourceSessionPhase.Idle -> StandardSourceConnectionState.Idle
            StandardSourceSessionPhase.Dialing -> StandardSourceConnectionState.Dialing
            StandardSourceSessionPhase.Authenticating -> StandardSourceConnectionState.Authenticating
            StandardSourceSessionPhase.Negotiating -> StandardSourceConnectionState.Negotiating
            StandardSourceSessionPhase.Ready -> StandardSourceConnectionState.Ready
            StandardSourceSessionPhase.Streaming -> StandardSourceConnectionState.Streaming
            StandardSourceSessionPhase.Closed -> StandardSourceConnectionState.Closed
            StandardSourceSessionPhase.Failed -> StandardSourceConnectionState.Failed
        },
        connectionFailure = snapshot.failure,
        failureClass = snapshot.failureClass,
    )

    companion object {
        fun initial(profile: ProductCapabilityProfileV2): StandardSourceWorkspaceState =
            StandardSourceWorkspaceState(
                workspace = StandardWorkspace.Home,
                screenSource = StandardScreenSourceState.PermissionNotRequested,
                discovery = StandardTargetDiscoveryState.NotStarted,
                targets = emptyList(),
                selectedTarget = null,
                intent = StandardSourceIntentSummary.from(profile),
                connection = StandardSourceConnectionState.Idle,
                discoveryFailure = null,
            )
    }
}

private fun <T> Long.requireSingle(vararg candidates: Pair<Long, T>): T =
    candidates.singleOrNull { it.first == this }?.second
        ?: error("source workspace profile axis must contain exactly one supported intent")

/** Small, pure navigation policy used by the native workspace and its host journey check. */
internal fun standardWorkspaceNeedsStopConfirmation(
    current: StandardWorkspace,
    target: StandardWorkspace,
    sourceSessionActive: Boolean,
): Boolean = target == StandardWorkspace.Receiver &&
    current != StandardWorkspace.Receiver && sourceSessionActive

internal fun standardBackDestination(current: StandardWorkspace): StandardWorkspace? =
    if (current == StandardWorkspace.Home) null else StandardWorkspace.Home

internal data class StandardSourceFailurePresentation(
    val message: String,
    val primaryAction: String,
)

/** Maps typed/native failure facts to short user actions; raw exception text stays diagnostic-only. */
internal fun standardSourceFailurePresentation(
    failureClass: StandardSourceSessionFailure?,
    detail: String?,
): StandardSourceFailurePresentation? {
    return when (failureClass) {
        StandardSourceSessionFailure.Network,
        StandardSourceSessionFailure.Timeout ->
            StandardSourceFailurePresentation("连接中断", "重新连接")
        StandardSourceSessionFailure.AuthenticationRejected ->
            StandardSourceFailurePresentation("对端未允许连接或身份验证失败", "重新配对")
        StandardSourceSessionFailure.ProtocolIncompatible ->
            StandardSourceFailurePresentation("两端版本或能力暂不兼容", "重新连接")
        StandardSourceSessionFailure.UserCancelled ->
            StandardSourceFailurePresentation("本次连接已停止", "重新连接")
        null -> when {
            detail?.startsWith("请输入有效") == true ->
                StandardSourceFailurePresentation(detail, "修改地址")
            detail?.startsWith("本次共享未开始") == true ->
                StandardSourceFailurePresentation(detail, "再次授权")
            detail?.contains("route", ignoreCase = true) == true ->
                StandardSourceFailurePresentation("网络路径暂不可用", "检查网络")
            detail?.contains("drain", ignoreCase = true) == true ->
                StandardSourceFailurePresentation("上一连接仍在退出", "稍后重试")
            !detail.isNullOrBlank() ->
                StandardSourceFailurePresentation("本次操作未完成", "重新连接")
            else -> null
        }
    }
}
