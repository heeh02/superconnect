package com.superconnect.receiver

import android.content.Context
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import java.net.InetAddress
import java.net.Socket

internal enum class StandardSourceDialRouteKind { Loopback, Preferred, Default }

internal data class StandardSourcePathObservation(
    val preferredIdentity: Long?,
    val preferredFingerprint: String?,
    val defaultIdentity: Long?,
    val defaultFingerprint: String?,
    val terminalReason: StandardSourcePathTerminalReason? = null,
) {
    val preferredAvailable: Boolean get() = preferredIdentity != null
    val defaultAvailable: Boolean get() = defaultIdentity != null
}

internal data class StandardSourceRouteTransport(
    val kind: StandardSourceDialRouteKind,
    val identity: Long,
    val fingerprint: String,
    val transport: StandardSourceDialTransport,
    val remainsCurrent: () -> Boolean = { true },
    val authority: StandardSourceRouteAuthority = StandardSourceRouteAuthority(remainsCurrent),
)

/** Network callbacks and route-specific DNS/socket creation; policy remains in Rust. */
internal interface StandardSourceConnectionPlatform : AutoCloseable {
    fun start(observer: (StandardSourcePathObservation) -> Unit)
    fun observation(): StandardSourcePathObservation
    fun discoveryFingerprint(): String
    fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport?
}

internal class AndroidStandardSourceConnectionPlatform(
    context: Context,
    private val endpoint: StandardSourceEndpoint,
    private val log: (String) -> Unit = {},
) : StandardSourceConnectionPlatform {
    private data class Candidate(val network: Network, val fingerprint: String)

    private val connectivity = context.applicationContext
        .getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val lock = Any()
    private val loopback = standardSourceLoopbackAddresses(endpoint.host)
    private val candidates = mutableMapOf<Long, Candidate>()
    private val preferredCallbacks = StandardSourcePlatformCallbackEpoch<Long>()
    private val defaultCallbacks = StandardSourcePlatformCallbackEpoch<Unit>()
    private val routeAuthorities = StandardSourceRouteAuthorityRegistry()
    private val routeDrain = StandardSourceRouteDrainOwner(terminal = ::publishRouteDrainTerminal)
    private var publicationEpoch = 0L
    private val registrations = StandardSourceCallbackRegistrations<ConnectivityManager.NetworkCallback>(
        connectivity::unregisterNetworkCallback,
    )
    private var defaultCandidate: Candidate? = null
    private var observer: ((StandardSourcePathObservation) -> Unit)? = null
    private var started = false

    private val preferredCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = updateCandidate(network, allowCreate = true)
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) =
            updateCandidate(network, properties, allowCreate = false)
        override fun onCapabilitiesChanged(network: Network, capabilities: NetworkCapabilities) =
            if (isPreferred(capabilities)) updateCandidate(
                network, capabilities = capabilities, allowCreate = false,
            ) else invalidateCandidate(network)
        override fun onLost(network: Network) {
            invalidateCandidate(network)
        }
    }
    private val defaultCallback = object : ConnectivityManager.NetworkCallback() {
        override fun onAvailable(network: Network) = updateDefault(network, allowCreate = true)
        override fun onLinkPropertiesChanged(network: Network, properties: LinkProperties) =
            updateDefault(network, properties, allowCreate = false)
        override fun onLost(network: Network) {
            val callback: ((StandardSourcePathObservation) -> Unit)?
            val snapshot: StandardSourcePathObservation
            val revoked: List<StandardSourceRouteAuthority>
            val reservation: StandardSourceRouteDrainReservation
            val epoch: Long
            synchronized(lock) {
                if (!started) return
                val before = observationLocked()
                defaultCallbacks.supersede(Unit)
                if (defaultCandidate?.network == network) {
                    defaultCandidate = null
                }
                snapshot = observationLocked()
                revoked = retireStaleRoutesLocked()
                reservation = routeDrain.reserve(revoked)
                callback = observer.takeIf { snapshot != before }
                epoch = if (callback != null) nextPublicationEpochLocked() else publicationEpoch
            }
            dispatchRouteMutation(epoch, reservation, snapshot, callback)
        }
    }

    override fun start(observer: (StandardSourcePathObservation) -> Unit) {
        val initial: StandardSourcePathObservation
        synchronized(lock) {
            check(!started) { "source path platform already started" }
            started = true
            preferredCallbacks.start()
            defaultCallbacks.start()
            this.observer = observer
            initial = observationLocked()
        }
        if (loopback != null) {
            observer(initial)
            return
        }
        val request = NetworkRequest.Builder()
            .addCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN)
            .build()
        standardSourceRegisterPlatformCallbacks(
            registrations, preferredCallback, defaultCallback,
            { connectivity.registerNetworkCallback(request, it) },
            connectivity::registerDefaultNetworkCallback,
        )
        connectivity.allNetworks.forEach { updateCandidate(it, allowCreate = true) }
        connectivity.activeNetwork?.let { updateDefault(it, allowCreate = true) }
    }

    override fun observation(): StandardSourcePathObservation = synchronized(lock) {
        observationLocked()
    }

    override fun discoveryFingerprint(): String = synchronized(lock) {
        val value = observationLocked()
        "${endpoint.host}:${endpoint.port}|${value.preferredIdentity}:${value.preferredFingerprint}|" +
            "${value.defaultIdentity}:${value.defaultFingerprint}"
    }

    override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport? {
        loopback?.let { addresses ->
            val snapshot = StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Loopback, LOOPBACK_ID, "loopback:${endpoint.host}",
            )
            val authority = synchronized(lock) {
                if (!started) return null
                routeAuthorities.issue(snapshot)
            }
            return StandardSourceRouteTransport(
                snapshot.kind, snapshot.identity, snapshot.fingerprint,
                StandardTcpDialTransport(socketFactory = ::Socket,
                    resolver = LiteralStandardSourceAddressResolver(addresses),
                    routeAuthority = authority),
                authority::isCurrent,
                authority,
            )
        }
        if (defaultRoute) {
            val pair = synchronized(lock) {
                if (!started) return null
                val current = defaultCandidate ?: return null
                val snapshot = StandardSourceRouteSnapshot(
                    StandardSourceDialRouteKind.Default,
                    DEFAULT_ROUTE_ID,
                    current.fingerprint,
                )
                current to routeAuthorities.issue(snapshot)
            }
            val snapshot = StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Default,
                DEFAULT_ROUTE_ID,
                pair.first.fingerprint,
            )
            val authority = pair.second
            return StandardSourceRouteTransport(
                snapshot.kind, snapshot.identity, snapshot.fingerprint,
                StandardTcpDialTransport(
                    // A default NetworkAgent can be cellular while a tether/AP interface still
                    // owns the target's on-link route. Binding the socket to that cellular Network
                    // bypasses the AP route; an unbound socket lets Android's kernel select it.
                    socketFactory = ::Socket,
                    resolver = BlockingStandardSourceAddressResolver { endpoint ->
                        InetAddress.getAllByName(endpoint.host).toList()
                    },
                    routeAuthority = authority,
                ),
                authority::isCurrent,
                authority,
            )
        }
        val pair = synchronized(lock) {
            if (!started) return null
            val entry = candidates.minByOrNull { it.key } ?: return null
            val snapshot = StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Preferred,
                entry.value.network.networkHandle,
                entry.value.fingerprint,
            )
            entry.value to routeAuthorities.issue(snapshot)
        }
        val selected = pair.first
        val authority = pair.second
        return StandardSourceRouteTransport(
            StandardSourceDialRouteKind.Preferred,
            selected.network.networkHandle,
            selected.fingerprint,
            StandardTcpDialTransport(
                socketFactory = { selected.network.socketFactory.createSocket() },
                resolver = AndroidStandardSourceAddressResolver(selected.network),
                routeAuthority = authority,
            ),
            authority::isCurrent,
            authority,
        )
    }

    private fun updateCandidate(
        network: Network,
        properties: LinkProperties? = null,
        capabilities: NetworkCapabilities? = null,
        allowCreate: Boolean,
    ) {
        if (loopback != null) return
        val ticket = synchronized(lock) {
            preferredCallbacks.begin(network.networkHandle,
                candidates.containsKey(network.networkHandle), allowCreate)
        } ?: return
        val caps = capabilities ?: runCatching {
            connectivity.getNetworkCapabilities(network)
        }.getOrNull()
        if (caps == null || !isPreferred(caps)) return invalidateCandidate(network)
        val links = properties ?: runCatching { connectivity.getLinkProperties(network) }.getOrNull()
        val fingerprint = links?.meaningfulFingerprint() ?: return
        val callback: ((StandardSourcePathObservation) -> Unit)?
        val snapshot: StandardSourcePathObservation
        val revoked: List<StandardSourceRouteAuthority>
        val reservation: StandardSourceRouteDrainReservation
        val epoch: Long
        synchronized(lock) {
            if (!preferredCallbacks.accepts(ticket)) return
            val before = observationLocked()
            val current = candidates[network.networkHandle]
            if (current?.network != network || current.fingerprint != fingerprint) {
                candidates[network.networkHandle] = Candidate(network, fingerprint)
            }
            snapshot = observationLocked()
            revoked = retireStaleRoutesLocked()
            reservation = routeDrain.reserve(revoked)
            callback = observer.takeIf { snapshot != before }
            epoch = if (callback != null) nextPublicationEpochLocked() else publicationEpoch
        }
        dispatchRouteMutation(epoch, reservation, snapshot, callback)
    }

    private fun invalidateCandidate(network: Network) {
        val callback: ((StandardSourcePathObservation) -> Unit)?
        val snapshot: StandardSourcePathObservation
        val revoked: List<StandardSourceRouteAuthority>
        val reservation: StandardSourceRouteDrainReservation
        val epoch: Long
        synchronized(lock) {
            if (!started) return
            val before = observationLocked()
            preferredCallbacks.supersede(network.networkHandle)
            candidates.remove(network.networkHandle)
            snapshot = observationLocked()
            revoked = retireStaleRoutesLocked()
            reservation = routeDrain.reserve(revoked)
            callback = observer.takeIf { snapshot != before }
            epoch = if (callback != null) nextPublicationEpochLocked() else publicationEpoch
        }
        dispatchRouteMutation(epoch, reservation, snapshot, callback)
    }

    private fun isPreferred(caps: NetworkCapabilities): Boolean =
        !caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN) &&
            (caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET))

    private fun updateDefault(
        network: Network,
        properties: LinkProperties? = null,
        allowCreate: Boolean,
    ) {
        if (loopback != null) return
        val ticket = synchronized(lock) {
            defaultCallbacks.begin(Unit,
                defaultCandidate?.network == network, allowCreate)
        } ?: return
        val fingerprint = (properties ?: runCatching {
            connectivity.getLinkProperties(network)
        }.getOrNull())?.meaningfulFingerprint() ?: return
        val callback: ((StandardSourcePathObservation) -> Unit)?
        val snapshot: StandardSourcePathObservation
        val revoked: List<StandardSourceRouteAuthority>
        val reservation: StandardSourceRouteDrainReservation
        val epoch: Long
        synchronized(lock) {
            if (!defaultCallbacks.accepts(ticket)) return
            val before = observationLocked()
            if (defaultCandidate?.network != network ||
                defaultCandidate?.fingerprint != fingerprint) {
                defaultCandidate = Candidate(network, fingerprint)
            }
            snapshot = observationLocked()
            revoked = retireStaleRoutesLocked()
            reservation = routeDrain.reserve(revoked)
            callback = observer.takeIf { snapshot != before }
            epoch = if (callback != null) nextPublicationEpochLocked() else publicationEpoch
        }
        dispatchRouteMutation(epoch, reservation, snapshot, callback)
    }

    private fun observationLocked(): StandardSourcePathObservation {
        if (loopback != null) return StandardSourcePathObservation(
            LOOPBACK_ID, "loopback:${endpoint.host}", LOOPBACK_ID, "loopback:${endpoint.host}",
        )
        val preferred = candidates.minByOrNull { it.key }?.value
        return StandardSourcePathObservation(
            preferred?.network?.networkHandle,
            preferred?.fingerprint,
            defaultCandidate?.let { DEFAULT_ROUTE_ID },
            defaultCandidate?.fingerprint,
        )
    }

    private fun dispatchRouteMutation(
        epoch: Long,
        reservation: StandardSourceRouteDrainReservation,
        snapshot: StandardSourcePathObservation,
        callback: ((StandardSourcePathObservation) -> Unit)?,
    ) {
        if (callback == null) {
            routeDrain.retire(reservation)
            return
        }
        routeDrain.publish(reservation, snapshot, callback, stillCurrent = {
            synchronized(lock) { started && publicationEpoch == epoch }
        })
    }

    private fun nextPublicationEpochLocked(): Long {
        publicationEpoch = standardSourceNextPositive(publicationEpoch)
        return publicationEpoch
    }

    private fun publishRouteDrainTerminal() {
        val callback: ((StandardSourcePathObservation) -> Unit)?
        val snapshot: StandardSourcePathObservation
        synchronized(lock) {
            if (!started) return
            nextPublicationEpochLocked()
            callback = observer
            snapshot = observationLocked().copy(
                preferredIdentity = null, preferredFingerprint = null,
                defaultIdentity = null, defaultFingerprint = null,
                terminalReason = StandardSourcePathTerminalReason.RouteDrainFailed)
        }
        callback?.invoke(snapshot)
    }

    private fun retireStaleRoutesLocked(): List<StandardSourceRouteAuthority> {
        val preferred = candidates.minByOrNull { it.key }?.value?.let {
            StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Preferred,
                it.network.networkHandle,
                it.fingerprint,
            )
        }
        val default = defaultCandidate?.let {
            StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Default,
                DEFAULT_ROUTE_ID,
                it.fingerprint,
            )
        }
        val local = loopback?.let {
            StandardSourceRouteSnapshot(
                StandardSourceDialRouteKind.Loopback,
                LOOPBACK_ID,
                "loopback:${endpoint.host}",
            )
        }
        return routeAuthorities.retireStale(preferred, default, local)
    }

    override fun close() {
        val revoked: List<StandardSourceRouteAuthority>
        synchronized(lock) {
            nextPublicationEpochLocked()
            revoked = routeAuthorities.closeClaims()
            if (started) {
                started = false
                observer = null
                candidates.clear()
                defaultCandidate = null
                preferredCallbacks.close()
                defaultCallbacks.close()
            }
        }
        val callbacksDrained = registrations.closeAndReport()
        val routesDrained = routeDrain.closeAndReport(revoked.distinct(), ROUTE_DRAIN_CLOSE_MS)
        check(callbacksDrained && routesDrained) {
            "source path callbacks/routes did not drain"
        }
    }

    private fun LinkProperties.meaningfulFingerprint(): String = listOf(
        interfaceName.orEmpty(),
        linkAddresses.map { it.toString() }.sorted().joinToString(","),
        routes.map { it.toString() }.sorted().joinToString(","),
        dnsServers.mapNotNull { it.hostAddress }.sorted().joinToString(","),
    ).joinToString("|")

    private companion object {
        const val LOOPBACK_ID = Long.MAX_VALUE
        // Default transport uses the process socket so Android can select an on-link AP route even
        // when ConnectivityManager exposes a cellular NetworkAgent as the active default.
        const val DEFAULT_ROUTE_ID = Long.MIN_VALUE
        const val ROUTE_DRAIN_CLOSE_MS = 1_000L
    }
}
