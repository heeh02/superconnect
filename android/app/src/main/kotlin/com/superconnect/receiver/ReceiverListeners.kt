package com.superconnect.receiver

/**
 * Owns concrete Android sockets for Rust-issued listener attempts. Port 8888..8895 probing is one
 * wireless bind effect; only Rust may decide whether a later bind attempt exists.
 */
internal class ReceiverListeners(
    private val onPeer: (TcpPeer) -> Unit,
    private val log: (String) -> Unit = {},
) {
    var onListening: ((ListenerRoute, attemptId: Long, endpointGeneration: Long,
        address: String, port: Int) -> Unit)? = null
    var onListenFailed: ((ListenerRoute, attemptId: Long, endpointGeneration: Long,
        address: String) -> Unit)? = null

    private data class Binding(
        val attemptId: Long,
        val endpointGeneration: Long,
        val listener: TcpServerTransport,
    )

    private var wired: Binding? = null
    private var wireless: Binding? = null

    @Synchronized
    fun start(
        route: ListenerRoute,
        attemptId: Long,
        endpointGeneration: Long,
        address: String,
        preferredPort: Int,
        portAttempts: Int,
    ) {
        require(attemptId > 0 && address.isNotEmpty() && preferredPort >= 0 && portAttempts > 0)
        require(route == ListenerRoute.Wireless || endpointGeneration == 0L)
        require(route == ListenerRoute.Wired || endpointGeneration > 0L)
        check(binding(route) == null) { "Rust started $route before stopping its prior attempt" }

        val listener = TcpServerTransport(log = { log("[${route.name.lowercase()}] $it") })
        val binding = Binding(attemptId, endpointGeneration, listener)
        listener.onPeer = onPeer
        listener.onListening = { boundAddress, actualPort ->
            val current = synchronized(this) { binding(route) === binding }
            if (current) onListening?.invoke(
                route, attemptId, endpointGeneration, boundAddress, actualPort,
            )
        }
        listener.onListenFailed = { failedAddress, _ ->
            val current = synchronized(this) {
                if (binding(route) === binding) {
                    setBinding(route, null)
                    true
                } else {
                    false
                }
            }
            if (current) onListenFailed?.invoke(
                route, attemptId, endpointGeneration, failedAddress,
            )
        }
        setBinding(route, binding)
        val origin = if (route == ListenerRoute.Wired) ListenerOrigin.Wired else ListenerOrigin.Wireless
        listener.start(address, preferredPort, origin, portAttempts)
    }

    @Synchronized
    fun stop(route: ListenerRoute, attemptId: Long) {
        val current = binding(route) ?: return
        if (current.attemptId != attemptId) return
        setBinding(route, null)
        current.listener.stop()
    }

    @Synchronized
    fun stopAll() {
        val currentWired = wired
        val currentWireless = wireless
        wired = null
        wireless = null
        currentWireless?.listener?.stop()
        currentWired?.listener?.stop()
    }

    private fun binding(route: ListenerRoute): Binding? = when (route) {
        ListenerRoute.Wired -> wired
        ListenerRoute.Wireless -> wireless
    }

    private fun setBinding(route: ListenerRoute, value: Binding?) {
        when (route) {
            ListenerRoute.Wired -> wired = value
            ListenerRoute.Wireless -> wireless = value
        }
    }
}
