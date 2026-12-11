package com.superconnect.receiver

/** Platform effects executed by Android. No retry or endpoint decision is allowed in this seam. */
internal interface ListenerPlatformDriver {
    fun startListener(
        route: ListenerRoute,
        endpointGeneration: Long,
        attemptId: Long,
        address: String,
        preferredPort: Int,
        portAttempts: Int,
    )
    fun stopListener(route: ListenerRoute, attemptId: Long)
    fun armTimer(route: ListenerRoute, token: Long, delayMs: Long)
    fun cancelTimer(route: ListenerRoute, token: Long)
}

internal data class ReceiverListenerSnapshot(
    val running: Boolean,
    val desiredWirelessAddress: String,
    val wirelessPort: Int,
    val wiredPhase: ListenerPhase,
    val wirelessPhase: ListenerPhase,
)

/**
 * Executes pull effects from [ListenerLifecycle]. Concrete addresses stay here; generations and all
 * lifecycle/retry decisions remain in Rust.
 */
internal class ReceiverListenerRuntime(
    private val driver: ListenerPlatformDriver,
    private val lifecycle: ListenerLifecycle = ListenerLifecycle(),
    private val onListening: (ListenerRoute, String, Int) -> Unit = { _, _, _ -> },
    private val onAction: (ListenerAction) -> Unit = {},
    private val onChanged: () -> Unit = {},
) : AutoCloseable {
    private val wirelessAddresses = HashMap<Long, String>()
    private var desiredWirelessAddress = ""
    private var wirelessPort = 0
    private var closed = false

    @Synchronized
    fun start() {
        check(!closed) { "listener runtime is closed" }
        execute(lifecycle.apply(ListenerEvent(ListenerEventKind.AppStarted)))
    }

    @Synchronized
    fun observeWirelessEndpoint(generation: Long, address: String) {
        check(!closed) { "listener runtime is closed" }
        require(generation > 0) { "wireless endpoint generation must be positive" }
        val before = lifecycle.snapshot()
        if (generation <= before.wirelessObservationGeneration) {
            // Still pass the fact to Rust so stale-generation behavior is exercised by the authority.
            execute(lifecycle.apply(wirelessEvent(generation, address, before)))
            return
        }
        if (address.isNotEmpty()) wirelessAddresses[generation] = address
        val effects = lifecycle.apply(wirelessEvent(generation, address, before))
        val after = lifecycle.snapshot()
        if (after.wirelessObservationGeneration == generation) {
            desiredWirelessAddress = if (after.wirelessEndpointGeneration == generation) address else ""
            if (desiredWirelessAddress.isEmpty()) wirelessPort = 0
            wirelessAddresses.keys.removeAll { it != after.wirelessEndpointGeneration }
        }
        execute(effects)
    }

    @Synchronized
    fun bindSucceeded(
        route: ListenerRoute,
        attemptId: Long,
        endpointGeneration: Long,
        address: String,
        port: Int,
    ) {
        check(!closed) { "listener runtime is closed" }
        require(attemptId > 0 && port > 0)
        val effects = lifecycle.apply(ListenerEvent(
            ListenerEventKind.BindSucceeded, route = route, attemptId = attemptId,
        ))
        val accepted = effects.any {
            it.kind == ListenerActionKind.Status && it.route == route &&
                it.status == ListenerStatus.Listening && it.attemptId == attemptId
        }
        if (accepted) {
            if (route == ListenerRoute.Wireless) {
                val snapshot = lifecycle.snapshot()
                check(endpointGeneration == snapshot.wirelessEndpointGeneration) {
                    "listener callback endpoint generation does not match Rust state"
                }
                wirelessPort = port
            }
            onListening(route, address, port)
        }
        execute(effects)
    }

    @Synchronized
    fun bindFailed(route: ListenerRoute, attemptId: Long) {
        check(!closed) { "listener runtime is closed" }
        require(attemptId > 0)
        val effects = lifecycle.apply(ListenerEvent(
            ListenerEventKind.BindFailed, route = route, attemptId = attemptId,
        ))
        if (effects.isNotEmpty() && route == ListenerRoute.Wireless) wirelessPort = 0
        execute(effects)
    }

    @Synchronized
    fun timerFired(route: ListenerRoute, token: Long) {
        check(!closed) { "listener runtime is closed" }
        require(token > 0)
        execute(lifecycle.apply(ListenerEvent(
            ListenerEventKind.TimerFired, route = route, timerToken = token,
        )))
    }

    @Synchronized
    fun snapshot(): ReceiverListenerSnapshot {
        val state = lifecycle.snapshot()
        return ReceiverListenerSnapshot(
            state.running, desiredWirelessAddress, wirelessPort,
            state.wiredPhase, state.wirelessPhase,
        )
    }

    @Synchronized
    fun stop() {
        if (closed) return
        execute(lifecycle.apply(ListenerEvent(ListenerEventKind.AppStopped)))
    }

    @Synchronized
    override fun close() {
        if (closed) return
        stop()
        closed = true
        lifecycle.close()
        wirelessAddresses.clear()
    }

    private fun wirelessEvent(
        generation: Long,
        address: String,
        before: ListenerLifecycleSnapshot,
    ): ListenerEvent {
        val kind = when {
            address.isEmpty() -> ListenerEventKind.WirelessEndpointUnavailable
            before.wirelessEndpointGeneration == 0L -> ListenerEventKind.WirelessEndpointAvailable
            else -> ListenerEventKind.WirelessEndpointChanged
        }
        return ListenerEvent(kind, ListenerRoute.Wireless, endpointGeneration = generation)
    }

    private fun execute(effects: List<ListenerAction>) {
        for (effect in effects) {
            onAction(effect)
            when (effect.kind) {
                ListenerActionKind.StartListener -> {
                    val route = requireNotNull(effect.route)
                    val address = when (route) {
                        ListenerRoute.Wired -> WIRED_ADDRESS
                        ListenerRoute.Wireless -> checkNotNull(
                            wirelessAddresses[effect.endpointGeneration]
                        ) { "missing wireless endpoint generation ${effect.endpointGeneration}" }
                    }
                    driver.startListener(
                        route, effect.endpointGeneration, effect.attemptId, address, PORT,
                        if (route == ListenerRoute.Wireless) LAN_PORT_ATTEMPTS else 1,
                    )
                }
                ListenerActionKind.StopListener -> {
                    val route = requireNotNull(effect.route)
                    if (route == ListenerRoute.Wireless) wirelessPort = 0
                    driver.stopListener(route, effect.attemptId)
                }
                ListenerActionKind.ArmTimer -> driver.armTimer(
                    requireNotNull(effect.route), effect.timerToken, effect.delayMs,
                )
                ListenerActionKind.CancelTimer -> driver.cancelTimer(
                    requireNotNull(effect.route), effect.timerToken,
                )
                ListenerActionKind.Status -> Unit
            }
        }
        if (effects.isNotEmpty()) onChanged()
    }

    private companion object {
        const val WIRED_ADDRESS = "127.0.0.1"
        const val PORT = 8888
        const val LAN_PORT_ATTEMPTS = 8
    }
}
