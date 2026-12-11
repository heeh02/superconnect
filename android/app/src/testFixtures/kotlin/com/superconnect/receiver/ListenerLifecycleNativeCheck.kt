package com.superconnect.receiver

private data class DriverCall(
    val kind: String,
    val route: ListenerRoute,
    val attempt: Long = 0,
    val generation: Long = 0,
    val address: String = "",
    val token: Long = 0,
    val delayMs: Long = 0,
    val portAttempts: Int = 0,
)

private class FakeListenerDriver : ListenerPlatformDriver {
    val calls = mutableListOf<DriverCall>()

    override fun startListener(
        route: ListenerRoute,
        endpointGeneration: Long,
        attemptId: Long,
        address: String,
        preferredPort: Int,
        portAttempts: Int,
    ) {
        check(preferredPort == 8888)
        calls += DriverCall(
            "start", route, attemptId, endpointGeneration, address,
            portAttempts = portAttempts,
        )
    }

    override fun stopListener(route: ListenerRoute, attemptId: Long) {
        calls += DriverCall("stop", route, attemptId)
    }

    override fun armTimer(route: ListenerRoute, token: Long, delayMs: Long) {
        calls += DriverCall("arm", route, token = token, delayMs = delayMs)
    }

    override fun cancelTimer(route: ListenerRoute, token: Long) {
        calls += DriverCall("cancel", route, token = token)
    }
}

fun main() {
    checkRustReducerVectors()
    checkAndroidDriverVectors()
    println("Android active Rust listener lifecycle: retry/generation/stale/stop vectors passed")
}

private fun checkRustReducerVectors() {
    ListenerLifecycle().use { lifecycle ->
        val started = lifecycle.apply(ListenerEvent(ListenerEventKind.AppStarted))
        val wired = started.single { it.kind == ListenerActionKind.StartListener }
        check(wired.route == ListenerRoute.Wired && wired.attemptId > 0)

        val failed = lifecycle.apply(ListenerEvent(
            ListenerEventKind.BindFailed, ListenerRoute.Wired, attemptId = wired.attemptId,
        ))
        val timer = failed.single { it.kind == ListenerActionKind.ArmTimer }
        check(timer.delayMs == 1_000L)
        check(lifecycle.apply(ListenerEvent(
            ListenerEventKind.TimerFired, ListenerRoute.Wired, timerToken = timer.timerToken + 1,
        )).isEmpty())
        val retried = lifecycle.apply(ListenerEvent(
            ListenerEventKind.TimerFired, ListenerRoute.Wired, timerToken = timer.timerToken,
        ))
        check(retried.any { it.kind == ListenerActionKind.StartListener && it.route == ListenerRoute.Wired })

        val firstLan = lifecycle.apply(ListenerEvent(
            ListenerEventKind.WirelessEndpointAvailable,
            ListenerRoute.Wireless,
            endpointGeneration = 10,
        )).single { it.kind == ListenerActionKind.StartListener }
        lifecycle.apply(ListenerEvent(
            ListenerEventKind.BindSucceeded,
            ListenerRoute.Wireless,
            attemptId = firstLan.attemptId,
        ))
        val changed = lifecycle.apply(ListenerEvent(
            ListenerEventKind.WirelessEndpointChanged,
            ListenerRoute.Wireless,
            endpointGeneration = 11,
        ))
        check(changed.any { it.kind == ListenerActionKind.StopListener && it.attemptId == firstLan.attemptId })
        val secondLan = changed.single { it.kind == ListenerActionKind.StartListener }
        check(secondLan.endpointGeneration == 11L)
        check(lifecycle.apply(ListenerEvent(
            ListenerEventKind.BindSucceeded,
            ListenerRoute.Wireless,
            attemptId = firstLan.attemptId,
        )).isEmpty())
        val unavailable = lifecycle.apply(ListenerEvent(
            ListenerEventKind.WirelessEndpointUnavailable,
            ListenerRoute.Wireless,
            endpointGeneration = 12,
        ))
        check(unavailable.any { it.kind == ListenerActionKind.StopListener && it.attemptId == secondLan.attemptId })
    }
}

private fun checkAndroidDriverVectors() {
    val driver = FakeListenerDriver()
    val accepted = mutableListOf<Triple<ListenerRoute, String, Int>>()
    ReceiverListenerRuntime(
        driver = driver,
        onListening = { route, address, port -> accepted += Triple(route, address, port) },
    ).use { runtime ->
        runtime.start()
        val firstWired = driver.calls.single { it.kind == "start" && it.route == ListenerRoute.Wired }
        runtime.bindFailed(ListenerRoute.Wired, firstWired.attempt)
        val wiredTimer = driver.calls.last { it.kind == "arm" && it.route == ListenerRoute.Wired }
        runtime.timerFired(ListenerRoute.Wired, wiredTimer.token + 100)
        check(driver.calls.count { it.kind == "start" && it.route == ListenerRoute.Wired } == 1)
        runtime.timerFired(ListenerRoute.Wired, wiredTimer.token)
        check(driver.calls.count { it.kind == "start" && it.route == ListenerRoute.Wired } == 2)

        runtime.observeWirelessEndpoint(1, "192.168.1.20")
        val firstLan = driver.calls.last { it.kind == "start" && it.route == ListenerRoute.Wireless }
        check(firstLan.portAttempts == 8 && firstLan.generation == 1L)
        runtime.bindSucceeded(
            ListenerRoute.Wireless, firstLan.attempt, firstLan.generation,
            firstLan.address, 8889,
        )
        check(runtime.snapshot().wirelessPort == 8889)

        runtime.observeWirelessEndpoint(2, "192.168.1.21")
        val secondLan = driver.calls.last { it.kind == "start" && it.route == ListenerRoute.Wireless }
        check(secondLan.generation == 2L && secondLan.address == "192.168.1.21")
        runtime.bindSucceeded(
            ListenerRoute.Wireless, firstLan.attempt, firstLan.generation,
            firstLan.address, 8890,
        )
        check(accepted.size == 1) { "stale bind success changed active listener" }

        runtime.observeWirelessEndpoint(3, "")
        check(runtime.snapshot().desiredWirelessAddress.isEmpty())
        check(driver.calls.any { it.kind == "stop" && it.attempt == secondLan.attempt })
        runtime.bindFailed(ListenerRoute.Wireless, secondLan.attempt)
        check(driver.calls.none {
            it.kind == "arm" && it.route == ListenerRoute.Wireless
        }) { "stale bind failure scheduled a retry" }

        runtime.observeWirelessEndpoint(4, "192.168.1.20")
        val sameIpFirst = driver.calls.last { it.kind == "start" && it.route == ListenerRoute.Wireless }
        runtime.bindSucceeded(
            ListenerRoute.Wireless, sameIpFirst.attempt, sameIpFirst.generation,
            sameIpFirst.address, 8888,
        )
        runtime.observeWirelessEndpoint(5, "192.168.1.20")
        val sameIpNewGeneration = driver.calls.last {
            it.kind == "start" && it.route == ListenerRoute.Wireless
        }
        check(sameIpNewGeneration.generation == 5L &&
            sameIpNewGeneration.attempt != sameIpFirst.attempt) {
            "same address with a new generation was not rebound"
        }
        runtime.bindFailed(ListenerRoute.Wireless, sameIpNewGeneration.attempt)
        val lanTimer = driver.calls.last { it.kind == "arm" && it.route == ListenerRoute.Wireless }
        runtime.stop()
        check(driver.calls.any {
            it.kind == "cancel" && it.route == ListenerRoute.Wireless && it.token == lanTimer.token
        }) { "app stop did not cancel the wireless retry" }
    }
}
