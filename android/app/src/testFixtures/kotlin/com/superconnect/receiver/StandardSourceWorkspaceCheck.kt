package com.superconnect.receiver

private fun expectFailure(block: () -> Unit) {
    check(runCatching(block).isFailure)
}

fun main() {
    val lockedAccess = StandardCommercialRuntimeAccess(
        castingAuthorized = false, sourceAuthorized = false,
    )
    check(!lockedAccess.receiverRuntimeAllowed)
    check(!lockedAccess.sourceWorkspaceAllowed && !lockedAccess.sourceCaptureAllowed)
    val supporterAccess = StandardCommercialRuntimeAccess(
        castingAuthorized = true, sourceAuthorized = false,
    )
    check(supporterAccess.receiverRuntimeAllowed)
    check(!supporterAccess.sourceWorkspaceAllowed && !supporterAccess.sourceCaptureAllowed)
    val allDeviceAccess = StandardCommercialRuntimeAccess(
        castingAuthorized = true, sourceAuthorized = true,
    )
    check(allDeviceAccess.receiverRuntimeAllowed)
    check(allDeviceAccess.sourceWorkspaceAllowed && allDeviceAccess.sourceCaptureAllowed)

    val initial = StandardSourceWorkspaceState.initial(ProductPolicy.sourceWorkspaceProfileV2)
    check(initial.workspace == StandardWorkspace.Home)
    check(initial.screenSource == StandardScreenSourceState.PermissionNotRequested)
    check(initial.discovery == StandardTargetDiscoveryState.NotStarted)
    check(initial.targets.isEmpty())
    check(initial.selectedTarget == null)
    check(initial.connection == StandardSourceConnectionState.Idle)
    check(initial.projectionAction == StandardProjectionAction.AwaitingPermission)
    check(initial.interactionPolicy == StandardInteractionPolicy.AwaitingTarget)
    check(!initial.canRequestProjection)

    check(initial.intent.localRole == IntentV2Role.Source)
    check(initial.intent.projection == IntentV2SourceTopology.Mirror)
    check(initial.intent.sinkPresentation == IntentV2SinkPresentation.Windowed)
    check(initial.intent.inputPolicy == IntentV2InputPolicy.ViewOnly)
    check(initial.intent.transport == IntentV2Transport.Reliable)
    check(initial.intent.topology == IntentV2Topology.Direct)

    val rootControl = StandardSourceWorkspaceState.initial(
        ProductPolicy.sourceWorkspaceProfileV2(controlOptIn = true),
    )
    check(rootControl.intent.inputPolicy == IntentV2InputPolicy.RemoteControl)
    check(StandardSourceWorkspaceState.initial(
        ProductPolicy.sourceWorkspaceProfileV2(controlOptIn = false),
    ).intent.inputPolicy == IntentV2InputPolicy.ViewOnly)

    val source = initial.select(StandardWorkspace.Source)
    check(source.workspace == StandardWorkspace.Source)
    check(source.screenSource == StandardScreenSourceState.PermissionNotRequested)
    check(source.discovery == StandardTargetDiscoveryState.NotStarted)
    check(source.targets.isEmpty())
    check(!source.canRequestProjection)
    check(source.select(StandardWorkspace.Receiver).workspace == StandardWorkspace.Receiver)

    check(standardWorkspaceNeedsStopConfirmation(
        StandardWorkspace.Source, StandardWorkspace.Receiver, sourceSessionActive = true))
    check(!standardWorkspaceNeedsStopConfirmation(
        StandardWorkspace.Source, StandardWorkspace.Receiver, sourceSessionActive = false))
    check(standardBackDestination(StandardWorkspace.Source, sourceSessionActive = true) ==
        StandardWorkspace.Home)
    check(standardBackDestination(StandardWorkspace.Home, sourceSessionActive = true) == null)

    check(standardSourceFailurePresentation(
        StandardSourceSessionFailure.AuthenticationRejected, "peer detail")?.primaryAction ==
        "重新配对")
    check(standardSourceFailurePresentation(null, "source session drain failed: IllegalStateException")?.message ==
        "上一连接仍在退出")

    val target = StandardSourceTarget("loopback", "127.0.0.1:8888", "127.0.0.1", 8888)
    val connecting = source.connecting(target)
    check(connecting.selectedTarget == target)
    check(connecting.connection == StandardSourceConnectionState.Dialing)
    val ready = connecting.observe(StandardSourceSessionSnapshot(
        generation = 7,
        phase = StandardSourceSessionPhase.Ready,
        peerId = "receiver",
        peerFrameMetaVersion = 2,
        failure = null,
    ))
    check(ready.connection == StandardSourceConnectionState.Ready)
    check(ready.canRequestProjection)

    // Failed owner has been detached for asynchronous drain. Disconnect must leave the waiting
    // UI even when there is no current owner or projection, so a later explicit connect is usable.
    val draining = connecting.copy(
        connection = StandardSourceConnectionState.Recovering,
        connectionFailure = "上一连接正在安全退出，请稍后重试",
    )
    val disconnected = draining.disconnected()
    check(disconnected.connection == StandardSourceConnectionState.Closed)
    check(disconnected.connectionFailure == null)
    check(disconnected.connection.toSourceTargetStatus("正在查找附近设备") == "已停止")
    check(StandardSourceConnectionState.Failed.toSourceTargetStatus("ignored") == "连接失败")
    check(disconnected.screenSource == StandardScreenSourceState.PermissionNotRequested) {
        "disconnect retained a stale MediaProjection-ready fact"
    }
    check(!disconnected.canRequestProjection)
    check(disconnected.disconnected() == disconnected)
    check(disconnected.connecting(target).connection == StandardSourceConnectionState.Dialing)

    val compact = standardSourceDashboardLayout(
        viewportWidthPx = 720,
        viewportHeightPx = 1_280,
        density = 2f,
    )
    check(compact.columnCount == 1)
    check(compact.contentWidthPx == 656)
    check(compact.cardWidthPx == 656)
    check(compact.horizontalMarginPx == 32)

    val wide = standardSourceDashboardLayout(
        viewportWidthPx = 1_600,
        viewportHeightPx = 1_000,
        density = 2f,
    )
    check(wide.columnCount == 2)
    check(wide.contentWidthPx == 1_536)
    check(wide.cardWidthPx == 756)
    check(wide.horizontalMarginPx == 32)

    expectFailure { standardSourceDashboardLayout(0, 1_000, 2f) }
    expectFailure { standardSourceDashboardLayout(1_000, 1_000, 0f) }

    println("ok: Android Standard source workspace is typed, honest, and responsive")
}
