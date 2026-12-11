package com.superconnect.receiver

import android.content.Context
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import java.net.InetAddress
import java.util.Locale

/** The one DNS-SD service type used by Superconnect listener advertisements. */
internal const val STANDARD_SOURCE_DISCOVERY_SERVICE_TYPE = "_superconnect._tcp"

/** A resolved listener endpoint. Discovery carries address identity only, never auth or product facts. */
internal data class StandardSourceDiscoveredEndpoint(
    val serviceName: String,
    val host: String,
    val port: Int,
) {
    init {
        require(serviceName.isNotBlank()) { "discovered service name must not be blank" }
        require(host.isNotBlank()) { "discovered service host must not be blank" }
        require(port in 1..65535) { "discovered service port must be valid" }
    }

    val key: StandardSourceDiscoveredEndpointKey
        get() = StandardSourceDiscoveredEndpointKey(serviceName, host, port)

    fun target(): StandardSourceTarget = StandardSourceTarget(
        id = "nsd:${key.value}",
        displayName = serviceName.trim().removeSuffix("."),
        host = host.trim().removePrefix("[").removeSuffix("]").removeSuffix("."),
        port = port,
    )
}

/** Stable discovery identity: service, resolved host, and listener port all participate. */
internal class StandardSourceDiscoveredEndpointKey private constructor(
    val value: String,
) {
    constructor(serviceName: String, host: String, port: Int) : this(
        listOf(
            normalizeService(serviceName),
            normalizeHost(host),
            port.toString(),
        ).joinToString("|"),
    ) {
        require(serviceName.isNotBlank() && host.isNotBlank() && port in 1..65535)
    }

    companion object {
        private fun normalizeService(value: String): String =
            value.trim().removeSuffix(".").lowercase(Locale.ROOT)

        private fun normalizeHost(value: String): String = value.trim()
            .removePrefix("[").removeSuffix("]").removeSuffix(".")
            .lowercase(Locale.ROOT)
    }
}

/** Endpoint identity used when discovered and manually entered addresses are merged. */
internal class StandardSourceTargetEndpointKey private constructor(
    val value: String,
) {
    constructor(target: StandardSourceTarget) : this(
        "${normalizeHost(target.host)}:${target.port}",
    ) {
        require(target.host.isNotBlank() && target.port in 1..65535)
    }

    companion object {
        private fun normalizeHost(value: String): String = value.trim()
            .removePrefix("[").removeSuffix("]").removeSuffix(".")
            .lowercase(Locale.ROOT)
    }
}

/** Discovered targets first, then the manual target if it is a distinct endpoint. */
internal fun mergeStandardSourceTargets(
    discovered: List<StandardSourceTarget>,
    manual: StandardSourceTarget?,
): List<StandardSourceTarget> {
    val result = LinkedHashMap<String, StandardSourceTarget>()
    discovered.forEach { target ->
        if (target.port in 1..65535 && target.host.isNotBlank()) {
            result.putIfAbsent(StandardSourceTargetEndpointKey(target).value, target)
        }
    }
    manual?.takeIf { it.port in 1..65535 && it.host.isNotBlank() }?.let { target ->
        result.putIfAbsent(StandardSourceTargetEndpointKey(target).value, target)
    }
    return result.values.toList()
}

internal data class StandardSourceReceiverDiscoverySnapshot(
    val browsing: Boolean,
    val targets: List<StandardSourceTarget>,
    val failure: String? = null,
)

/** Thin framework-free effect boundary for the source-side discovery owner. */
internal interface StandardSourceReceiverDiscoveryDriver : AutoCloseable {
    interface Callbacks {
        fun resolved(endpoint: StandardSourceDiscoveredEndpoint)
        fun serviceLost(serviceName: String)
        fun failed(detail: String)
    }

    fun start(callbacks: Callbacks)
    fun stop()
    override fun close() = stop()
}

/**
 * Owns the Source-side browse lifetime and the stable resolved-target set.
 * Authorization and workspace activity are explicit gates; discovery never changes connection phase.
 */
internal class StandardSourceReceiverDiscoveryOwner(
    private val driver: StandardSourceReceiverDiscoveryDriver,
    private val publish: (StandardSourceReceiverDiscoverySnapshot) -> Unit = {},
) : AutoCloseable {
    private val lock = Any()
    private val targets = LinkedHashMap<String, StandardSourceDiscoveredEndpoint>()
    private var authorized = false
    private var sourceWorkspaceActive = false
    private var started = false
    private var browsing = false
    private var closed = false
    private var browseGeneration = 0L
    private var failure: String? = null

    /** Called by the authorized composition root before the Source workspace can be selected. */
    fun start() {
        val shouldStart = synchronized(lock) {
            if (closed || started) false else {
                started = true
                true
            }
        }
        if (shouldStart) reconcile()
    }

    fun setAuthorized(value: Boolean) {
        synchronized(lock) { authorized = value }
        reconcile()
    }

    fun setSourceWorkspaceActive(value: Boolean) {
        synchronized(lock) { sourceWorkspaceActive = value }
        reconcile()
    }

    fun snapshot(): StandardSourceReceiverDiscoverySnapshot = synchronized(lock) { snapshotLocked() }

    override fun close() {
        synchronized(lock) {
            if (!closed) {
                closed = true
                started = false
                authorized = false
                sourceWorkspaceActive = false
                browsing = false
                browseGeneration = nextGeneration(browseGeneration)
                targets.clear()
                failure = null
            }
        }
        publish(StandardSourceReceiverDiscoverySnapshot(false, emptyList(), null))
        driver.close()
    }

    private fun reconcile() {
        val action = synchronized(lock) {
            val shouldBrowse = started && authorized && sourceWorkspaceActive && !closed
            when {
                shouldBrowse && !browsing -> {
                    browsing = true
                    failure = null
                    browseGeneration = nextGeneration(browseGeneration)
                    true
                }
                !shouldBrowse && browsing -> {
                    browsing = false
                    browseGeneration = nextGeneration(browseGeneration)
                    targets.clear()
                    failure = null
                    false
                }
                else -> null
            }
        }
        when (action) {
            true -> {
                publish(snapshot())
                try {
                    driver.start(callbacksFor(synchronized(lock) { browseGeneration }))
                } catch (error: Throwable) {
                    failed(
                        synchronized(lock) { browseGeneration },
                        error.message ?: error.javaClass.simpleName,
                    )
                }
            }
            false -> {
                driver.stop()
                publish(snapshot())
            }
            null -> Unit
        }
    }

    private fun snapshotLocked() = StandardSourceReceiverDiscoverySnapshot(
        browsing = browsing,
        targets = targets.values.map { it.target() },
        failure = failure,
    )

    private fun callbacksFor(generation: Long) =
        object : StandardSourceReceiverDiscoveryDriver.Callbacks {
            override fun resolved(endpoint: StandardSourceDiscoveredEndpoint) =
                resolved(generation, endpoint)

            override fun serviceLost(serviceName: String) = serviceLost(generation, serviceName)

            override fun failed(detail: String) = failed(generation, detail)
        }

    private fun resolved(generation: Long, endpoint: StandardSourceDiscoveredEndpoint) {
        val snapshot = synchronized(lock) {
            if (!browsing || closed || generation != browseGeneration) return
            // A service update is a replacement, not a second device. Keep only its current
            // resolved endpoint while retaining service/host/port deduplication as the key.
            val serviceKey = endpoint.serviceName.trim().removeSuffix(".")
                .lowercase(Locale.ROOT)
            targets.entries.removeIf { it.value.serviceName.trim().removeSuffix(".")
                .lowercase(Locale.ROOT) == serviceKey && it.key != endpoint.key.value }
            targets[endpoint.key.value] = endpoint
            failure = null
            snapshotLocked()
        }
        publish(snapshot)
    }

    private fun serviceLost(generation: Long, serviceName: String) {
        val snapshot = synchronized(lock) {
            if (closed || !browsing || generation != browseGeneration) return
            val serviceKey = serviceName.trim().removeSuffix(".").lowercase(Locale.ROOT)
            targets.entries.removeIf { it.value.serviceName.trim().removeSuffix(".")
                .lowercase(Locale.ROOT) == serviceKey }
            snapshotLocked()
        }
        publish(snapshot)
    }

    private fun failed(generation: Long, detail: String) {
        val snapshot = synchronized(lock) {
            if (closed || !browsing || generation != browseGeneration) return
            browsing = false
            targets.clear()
            failure = detail.takeIf { it.isNotBlank() } ?: "NSD browse failed"
            snapshotLocked()
        }
        driver.stop()
        publish(snapshot)
    }

    private fun nextGeneration(value: Long): Long =
        if (value == Long.MAX_VALUE) 1L else value + 1L
}

/** Android NSD adapter. All endpoint resolution remains inside this framework effect. */
@Suppress("DEPRECATION")
internal class AndroidStandardSourceReceiverDiscoveryDriver(
    context: Context,
    private val log: (String) -> Unit = {},
) : StandardSourceReceiverDiscoveryDriver {
    private val nsd = context.applicationContext
        .getSystemService(Context.NSD_SERVICE) as NsdManager
    private val lock = Any()
    private var listener: NsdManager.DiscoveryListener? = null
    private var callbacks: StandardSourceReceiverDiscoveryDriver.Callbacks? = null

    override fun start(callbacks: StandardSourceReceiverDiscoveryDriver.Callbacks) {
        synchronized(lock) {
            if (listener != null) return
            this.callbacks = callbacks
        }
        val created = object : NsdManager.DiscoveryListener {
            override fun onDiscoveryStarted(serviceType: String) {
                log("NSD browse started $serviceType")
            }

            override fun onServiceFound(serviceInfo: NsdServiceInfo) {
                if (!serviceInfo.serviceType.normalizedServiceType()
                        .equals(STANDARD_SOURCE_DISCOVERY_SERVICE_TYPE, ignoreCase = true)) return
                try {
                    nsd.resolveService(serviceInfo, resolver(serviceInfo))
                } catch (error: Throwable) {
                    log("NSD resolve failed: ${error.message ?: error.javaClass.simpleName}")
                }
            }

            override fun onServiceLost(serviceInfo: NsdServiceInfo) {
                currentCallbacks()?.serviceLost(serviceInfo.serviceName)
            }

            override fun onDiscoveryStopped(serviceType: String) {
                log("NSD browse stopped $serviceType")
            }

            override fun onStartDiscoveryFailed(serviceType: String, errorCode: Int) {
                val current = currentCallbacks()
                clearIfCurrent(this)
                current?.failed("NSD browse start failed: $errorCode")
            }

            override fun onStopDiscoveryFailed(serviceType: String, errorCode: Int) {
                log("NSD browse stop failed: $errorCode")
                clearIfCurrent(this)
            }
        }
        synchronized(lock) { listener = created }
        try {
            nsd.discoverServices(STANDARD_SOURCE_DISCOVERY_SERVICE_TYPE, NsdManager.PROTOCOL_DNS_SD, created)
        } catch (error: Throwable) {
            clearIfCurrent(created)
            callbacks.failed("NSD browse failed: ${error.message ?: error.javaClass.simpleName}")
        }
    }

    override fun stop() {
        val current = synchronized(lock) {
            val value = listener
            listener = null
            callbacks = null
            value
        }
        if (current != null) runCatching { nsd.stopServiceDiscovery(current) }
    }

    override fun close() = stop()

    private fun resolver(serviceInfo: NsdServiceInfo): NsdManager.ResolveListener =
        object : NsdManager.ResolveListener {
            override fun onResolveFailed(info: NsdServiceInfo, errorCode: Int) {
                log("NSD endpoint resolve failed: $errorCode")
            }

            override fun onServiceResolved(info: NsdServiceInfo) {
                val host = info.host?.canonicalHostAddress()
                if (host == null || info.port !in 1..65535) {
                    log("NSD resolved endpoint is invalid")
                    return
                }
                currentCallbacks()?.resolved(StandardSourceDiscoveredEndpoint(
                    serviceName = info.serviceName,
                    host = host,
                    port = info.port,
                ))
            }
        }

    private fun currentCallbacks() = synchronized(lock) { callbacks }

    private fun clearIfCurrent(value: NsdManager.DiscoveryListener) {
        synchronized(lock) {
            if (listener === value) {
                listener = null
                callbacks = null
            }
        }
    }

    private fun String.normalizedServiceType(): String = trim().removeSuffix(".")

    private fun InetAddress.canonicalHostAddress(): String? =
        hostAddress?.trim()?.takeIf { it.isNotEmpty() }
}
