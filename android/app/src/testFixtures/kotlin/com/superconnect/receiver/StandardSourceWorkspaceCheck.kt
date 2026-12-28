package com.superconnect.receiver

private fun expectFailure(block: () -> Unit) {
    check(runCatching(block).isFailure)
}

private fun checkManualEndpoints() {
    fun accepts(raw: String, port: String, host: String, expectedPort: Int) {
        val value = parseStandardSourceEndpoint(raw, port)
        check(value is StandardSourceEndpointInput.Valid && value.endpoint == StandardSourceEndpoint(host, expectedPort)) {
            "wrong endpoint for $raw and $port: $value"
        }
        check(standardSourceEndpointFromInput(value.endpoint.host, value.endpoint.port) == value.endpoint)
    }
    accepts(" 192.168.1.20 ", "", "192.168.1.20", 8888)
    accepts("127.0.0.1:18992", "", "127.0.0.1", 18992)
    accepts(" receiver.local:8890 ", "8890", "receiver.local", 8890)
    accepts("MY-WIN-12", "1", "MY-WIN-12", 1)
    accepts("receiver.local", " 65535 ", "receiver.local", 65535)
    accepts("::1", "", "::1", 8888)
    accepts("[::1]", "8891", "::1", 8891)
    accepts("[2001:db8::25]:443", "", "2001:db8::25", 443)
    accepts("2001:db8::25:443", "", "2001:db8::25:443", 8888)
    accepts("::ffff:192.168.0.2", "", "::ffff:192.168.0.2", 8888)
    val longest = listOf(63, 63, 63, 61).joinToString(".") { "a".repeat(it) }
    accepts("$longest:65535", "", longest, 65535)
    for (invalid in listOf(
        "", " ", ":8888", "a b", "host\nport", "a.b/c", "name@host", "host?x", ".receiver", "a..b", "-pc", "pc-",
        "host.", "https://receiver.local", "127.0.0.999", "127.1", "01.2.3.4", "1..2.3", "[127.0.0.1]", "[host]",
        "[::1", "::1]", "[::1]suffix", "[::1]:", "[::1]:89:9", "fe80::1%eth0", "a:b:c",
        "a".repeat(64) + ".local", longest + "z",
    )) {
        check(parseStandardSourceEndpoint(invalid, "") is StandardSourceEndpointInput.Problem) {
            "invalid manual endpoint accepted: $invalid"
        }
    }
    for (port in listOf("0", "65536", "+1", "8.5", "1a", "-1", "１２", "123456", "8 8")) {
        check(parseStandardSourceEndpoint("host", port) == StandardSourceEndpointInput.Problem.Port)
        check(parseStandardSourceEndpoint("host:$port", "") is StandardSourceEndpointInput.Problem)
    }
    for (host in listOf("192。168。0。1", "receiver．local")) {
        check(parseStandardSourceEndpoint(host, "8888") == StandardSourceEndpointInput.Problem.Dot)
    }
    check(parseStandardSourceEndpoint("[::1]:8891", "8888") == StandardSourceEndpointInput.Problem.Conflict)
    check(parseStandardSourceEndpoint("desk:8891", "8888") == StandardSourceEndpointInput.Problem.Conflict)
    check(standardSourceEndpointFromInput("desk:8891", 8888) == null)
}

fun main() {
    checkManualEndpoints()
    val initial = StandardSourceWorkspaceState.initial(ProductPolicy.sourceWorkspaceProfileV2)
    check(initial.workspace == StandardWorkspace.Home)
    check(initial.screenSource == StandardScreenSourceState.PermissionNotRequested)
    check(initial.discovery == StandardTargetDiscoveryState.NotStarted)
    check(initial.targets.isEmpty())
    check(initial.selectedTarget == null)
    check(initial.connection == StandardSourceConnectionState.Idle)
    check(initial.projectionAction == StandardProjectionAction.AwaitingTarget)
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
    check(standardBackDestination(StandardWorkspace.Source) ==
        StandardWorkspace.Home)
    check(standardBackDestination(StandardWorkspace.Receiver) == StandardWorkspace.Home)
    check(standardBackDestination(StandardWorkspace.Home) == null)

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
    check(ready.projectionAction == StandardProjectionAction.AwaitingPermission)
    check(ready.copy(screenSource = StandardScreenSourceState.PermissionDenied).canRequestProjection)
    check(!ready.copy(selectedTarget = null).canRequestProjection)
    check(!ready.select(StandardWorkspace.Home).canRequestProjection)
    val starting = ready.copy(screenSource = StandardScreenSourceState.Ready)
    check(!starting.canRequestProjection && starting.actionStatus == "正在准备画面")
    val streaming = starting.copy(connection = StandardSourceConnectionState.Streaming)
    check(!streaming.canRequestProjection && streaming.actionStatus == "共享中")
    check("正在共享" in streaming.screenDetail && "请求" !in streaming.screenDetail)
    check(!streaming.connection.canSelectTarget)
    check("恢复" in streaming.copy(connection = StandardSourceConnectionState.Recovering).screenDetail)

    for (current in listOf(connecting, ready, starting, streaming)) {
        val stopping = current.stopping()
        check(stopping.isStopping && !stopping.connection.canSelectTarget && !stopping.canRequestProjection)
        check(stopping.actionStatus == "正在停止" && stopping.screenDetail == "停止完成后可重新连接。")
        check(stopping.connection.toSourceTargetStatus("") == "正在停止")
        check(stopping.stopping() == stopping)
        check(stopping.select(StandardWorkspace.Home).select(StandardWorkspace.Receiver).isStopping)
        check(stopping.disconnected().connection == StandardSourceConnectionState.Closed)
    }
    val manual = StandardSourceTarget("manual:127.0.0.1:18992", "127.0.0.1:18992", "127.0.0.1", 18992)
    val named = StandardSourceTarget("nsd:desktop", "Desktop", "2001:db8::1", 8888)
    val listed = source.copy(targets = listOf(manual, named), selectedTarget = manual)
    check(listed.discoveredTargets == listOf(named))
    check(manual.dashboardLabel == "127.0.0.1:18992")
    check(named.dashboardLabel == "Desktop  ·  [2001:db8::1]:8888")
    check(listed.copy(connection = StandardSourceConnectionState.Streaming).targetDetail(true) ==
        "目标：127.0.0.1:18992")
    val draft = StandardSourceEndpointInput.Valid(StandardSourceEndpoint("desk", 8899))
    val selected = StandardSourceEndpointInput.Valid(StandardSourceEndpoint("127.0.0.1", 18992))
    check(listed.parseTarget(false, "desk:8899", "") == selected) { "hidden draft took precedence" }
    check(listed.parseTarget(true, "desk:8899", "") == draft) { "manual edit ignored" }
    check(listed.parseTarget(true, "", "") is StandardSourceEndpointInput.Problem)
    check(source.parseTarget(false, "desk:8899", "") is StandardSourceEndpointInput.Problem)
    check(listed.select(StandardWorkspace.Receiver).parseTarget(true, "desk:8899", "")
        is StandardSourceEndpointInput.Problem)
    for (phase in StandardSourceConnectionState.entries) {
        val state = listed.copy(connection = phase)
        val editable = phase in setOf(StandardSourceConnectionState.Idle,
            StandardSourceConnectionState.Closed, StandardSourceConnectionState.Failed)
        check(phase.canSelectTarget == editable)
        check((state.parseTarget(true, "desk:8899", "") == draft) == editable)
        check((state.parseTarget(false, "", "") == selected) == editable)
    }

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
