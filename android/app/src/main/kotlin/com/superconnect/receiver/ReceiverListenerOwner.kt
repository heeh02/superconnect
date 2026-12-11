package com.superconnect.receiver

import android.os.Handler

/** Android driver for the Rust-authoritative receiver listener lifecycle. */
internal class ReceiverListenerOwner(
    private val listeners: ReceiverListeners,
    private val wireless: WirelessService,
    private val mainHandler: Handler,
    private val runOnUiThread: (() -> Unit) -> Unit,
    private val onPresentationFact: (ReceiverPresentationFact) -> Unit,
    private val logWarning: (String) -> Unit,
) {
    private data class Timer(val token: Long, val runnable: Runnable)

    private val timers = HashMap<ListenerRoute, Timer>()
    private var wirelessGeneration = 0L
    private var disposed = false
    private val runtime: ReceiverListenerRuntime

    init {
        runtime = ReceiverListenerRuntime(
            driver = object : ListenerPlatformDriver {
                override fun startListener(
                    route: ListenerRoute,
                    endpointGeneration: Long,
                    attemptId: Long,
                    address: String,
                    preferredPort: Int,
                    portAttempts: Int,
                ) = listeners.start(
                    route, attemptId, endpointGeneration, address, preferredPort, portAttempts,
                )

                override fun stopListener(route: ListenerRoute, attemptId: Long) {
                    if (route == ListenerRoute.Wireless) wireless.stopAdvertise()
                    listeners.stop(route, attemptId)
                }

                override fun armTimer(route: ListenerRoute, token: Long, delayMs: Long) {
                    check(timers[route] == null) { "Rust armed two timers for $route" }
                    val runnable = Runnable {
                        val current = timers[route]
                        if (current?.token != token || disposed) return@Runnable
                        timers.remove(route)
                        runtime.timerFired(route, token)
                    }
                    timers[route] = Timer(token, runnable)
                    mainHandler.postDelayed(runnable, delayMs)
                }

                override fun cancelTimer(route: ListenerRoute, token: Long) {
                    val current = timers[route] ?: return
                    if (current.token != token) return
                    timers.remove(route)
                    mainHandler.removeCallbacks(current.runnable)
                }
            },
            onListening = { route, _, port ->
                if (route == ListenerRoute.Wireless) {
                    wireless.startAdvertise(DeviceInfo.deviceName(), port)
                }
            },
            onAction = ::publishListenerAction,
        )
    }

    val lanPort: Int get() = runtime.snapshot().wirelessPort

    fun start() {
        listeners.onListening = { route, attempt, endpointGeneration, address, port ->
            dispatch {
                runtime.bindSucceeded(route, attempt, endpointGeneration, address, port)
            }
        }
        listeners.onListenFailed = { route, attempt, _, address ->
            dispatch {
                logWarning("$route listener bind attempt $attempt failed on $address")
                runtime.bindFailed(route, attempt)
            }
        }
        wireless.onEnabledChanged = { dispatch { publishWirelessFact(wireless.wifiIpv4()) } }
        wireless.onWifiAddressChanged = { address -> dispatch { publishWirelessFact(address) } }
        dispatch {
            onPresentationFact(ReceiverPresentationFact.listenerStarting())
            runtime.start()
            publishWirelessFact(wireless.wifiIpv4())
        }
    }

    fun dispose() {
        if (disposed) return
        runtime.close()
        disposed = true
        timers.values.forEach { mainHandler.removeCallbacks(it.runnable) }
        timers.clear()
        listeners.stopAll()
        wireless.onEnabledChanged = null
        wireless.onWifiAddressChanged = null
    }

    private fun publishWirelessFact(observedAddress: String) {
        if (disposed) return
        val before = runtime.snapshot()
        check(wirelessGeneration < Long.MAX_VALUE) { "wireless endpoint generation exhausted" }
        wirelessGeneration += 1
        val address = if (wireless.enabled()) observedAddress else ""
        if (wirelessGeneration > 1 && address != before.desiredWirelessAddress) {
            onPresentationFact(ReceiverPresentationFact.listenerRebinding(
                before.wiredPhase == ListenerPhase.Listening))
        }
        runtime.observeWirelessEndpoint(wirelessGeneration, address)
    }

    private fun publishListenerAction(action: ListenerAction) {
        when (action.kind) {
            ListenerActionKind.Status -> if (action.status == ListenerStatus.Listening) {
                onPresentationFact(ReceiverPresentationFact.listenerListening())
            }
            ListenerActionKind.ArmTimer -> {
                val state = runtime.snapshot()
                val anotherRouteReady = when (action.route) {
                    ListenerRoute.Wired -> state.wirelessPhase == ListenerPhase.Listening
                    ListenerRoute.Wireless -> state.wiredPhase == ListenerPhase.Listening
                    null -> false
                }
                onPresentationFact(ReceiverPresentationFact.listenerRetryScheduled(
                    action.delayMs.coerceIn(0, Int.MAX_VALUE.toLong()).toInt(), anotherRouteReady))
            }
            else -> Unit
        }
    }

    private fun dispatch(action: () -> Unit) {
        runOnUiThread {
            if (!disposed) action()
        }
    }
}
