package com.superconnect.receiver

import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

/** Revocable authority shared by one captured platform route and every transport operation on it. */
internal class StandardSourceRouteAuthority(
    private val externalCurrent: () -> Boolean = { true },
) {
    private val lock = Object()
    private var current = true
    private var evidenceVersion = 1L
    private var activeLeases = 0
    private val revocationCallbacks = mutableListOf<() -> Unit>()

    internal inner class Lease internal constructor() : AutoCloseable {
        private val open = AtomicBoolean(true)

        /** The final authority check immediately surrounding an actual I/O/evidence operation. */
        fun <T> runIfCurrent(operation: () -> T): StandardSourceRouteUse<T> {
            val authorized = synchronized(lock) {
                open.get() && current
            }
            if (!authorized) {
                return StandardSourceRouteUse.Revoked
            }
            val value = operation()
            return synchronized(lock) {
                if (open.get() && current) StandardSourceRouteUse.Completed(value)
                else StandardSourceRouteUse.Revoked
            }
        }

        /** Atomic publication token; caller must immediately deliver outside every internal lock. */
        fun <T> commitIfCurrent(value: T): StandardSourceRouteUse<T> = synchronized(lock) {
            if (!open.get() || !current) StandardSourceRouteUse.Revoked
            else StandardSourceRouteUse.Completed(value)
        }

        fun isCurrent(): Boolean = open.get() && this@StandardSourceRouteAuthority.isCurrent()

        override fun close() {
            if (!open.compareAndSet(true, false)) return
            synchronized(lock) {
                activeLeases -= 1
                check(activeLeases >= 0)
                if (activeLeases == 0) lock.notifyAll()
            }
        }
    }

    fun claim(): Lease? {
        if (!isCurrent()) return null
        return synchronized(lock) {
            if (!current) null else {
                activeLeases += 1
                Lease()
            }
        }
    }

    fun isCurrent(): Boolean {
        val internal = synchronized(lock) { current }
        if (internal && !externalStillCurrent()) revoke()
        return synchronized(lock) { current }
    }

    private fun externalStillCurrent(): Boolean =
        runCatching(externalCurrent).getOrDefault(false)

    /** Marks the authority stale without invoking external transport callbacks. */
    internal fun markRevoked(): Boolean {
        val changed = synchronized(lock) {
            if (!current) false else {
                current = false
                evidenceVersion = standardSourceNextPositive(evidenceVersion)
                true
            }
        }
        synchronized(lock) { if (activeLeases == 0) lock.notifyAll() }
        return changed
    }

    fun evidenceVersionIfCurrent(): Long? = synchronized(lock) {
        evidenceVersion.takeIf { current }
    }

    fun acceptsEvidenceVersion(value: Long): Boolean = synchronized(lock) {
        current && evidenceVersion == value
    }

    /** Completes a marked revocation outside platform/owner locks; callbacks remain exactly once. */
    internal fun deliverRevocation() {
        val callbacks = synchronized(lock) {
            if (current) return
            revocationCallbacks.toList().also { revocationCallbacks.clear() }
        }
        callbacks.forEach { runCatching(it) }
    }

    /** Lock-free with respect to transport/platform locks; callbacks are invoked after marking. */
    fun revoke(): Boolean {
        val changed = markRevoked()
        deliverRevocation()
        return changed
    }

    fun onRevoked(callback: () -> Unit) {
        val invokeNow = synchronized(lock) {
            if (current) {
                revocationCallbacks += callback
                false
            } else true
        }
        if (invokeNow) callback()
    }

    fun awaitDrained(timeoutMs: Long): Boolean {
        require(timeoutMs >= 0)
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        synchronized(lock) {
            while (activeLeases != 0) {
                val remaining = deadline - System.nanoTime()
                if (remaining <= 0) return false
                val millis = TimeUnit.NANOSECONDS.toMillis(remaining)
                val nanos = (remaining - TimeUnit.MILLISECONDS.toNanos(millis)).toInt()
                try { lock.wait(millis, nanos) } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return false
                }
            }
            return true
        }
    }
}

internal sealed interface StandardSourceRouteUse<out T> {
    data class Completed<T>(val value: T) : StandardSourceRouteUse<T>
    data object Revoked : StandardSourceRouteUse<Nothing>
}

internal data class StandardSourceRouteSnapshot(
    val kind: StandardSourceDialRouteKind,
    val identity: Long,
    val fingerprint: String,
)

/** Issues a new authority per captured route; a revoked authority is never reused or revived. */
internal class StandardSourceRouteAuthorityRegistry {
    private val claims = mutableMapOf<StandardSourceRouteAuthority, StandardSourceRouteSnapshot>()

    @Synchronized fun issue(snapshot: StandardSourceRouteSnapshot): StandardSourceRouteAuthority =
        StandardSourceRouteAuthority().also { claims[it] = snapshot }

    @Synchronized fun retireStale(
        preferred: StandardSourceRouteSnapshot?,
        default: StandardSourceRouteSnapshot?,
        loopback: StandardSourceRouteSnapshot?,
    ): List<StandardSourceRouteAuthority> {
        val current = mapOf(
            StandardSourceDialRouteKind.Preferred to preferred,
            StandardSourceDialRouteKind.Default to default,
            StandardSourceDialRouteKind.Loopback to loopback,
        )
        return claims.filter { (authority, snapshot) ->
            !authority.isCurrent() || current[snapshot.kind] != snapshot
        }.keys.toList().also { values -> values.forEach(claims::remove) }
    }

    @Synchronized fun closeClaims(): List<StandardSourceRouteAuthority> =
        claims.keys.toList().also { claims.clear() }
}

/** External-lock helper rejecting callbacks whose lifecycle or per-key event was superseded. */
internal class StandardSourcePlatformCallbackEpoch<K : Any> {
    internal data class Ticket<K : Any>(
        val lifecycle: Long,
        val event: Long,
        val key: K,
    )
    private var lifecycle = 0L
    private var nextEvent = 0L
    private var started = false
    private val latest = mutableMapOf<K, Long>()

    fun start() {
        check(!started)
        lifecycle = standardSourceNextPositive(lifecycle)
        started = true
        latest.clear()
    }

    fun begin(key: K, currentExists: Boolean, allowCreate: Boolean): Ticket<K>? {
        if (!started || (!allowCreate && !currentExists)) return null
        nextEvent = standardSourceNextPositive(nextEvent)
        latest[key] = nextEvent
        return Ticket(lifecycle, nextEvent, key)
    }

    fun accepts(ticket: Ticket<K>): Boolean = started &&
        ticket.lifecycle == lifecycle && latest[ticket.key] == ticket.event

    fun supersede(key: K) {
        if (!started) return
        nextEvent = standardSourceNextPositive(nextEvent)
        latest[key] = nextEvent
    }

    fun close() {
        lifecycle = standardSourceNextPositive(lifecycle)
        started = false
        latest.clear()
    }
}

internal enum class StandardSourcePathTerminalReason { RouteDrainFailed }

internal data class StandardSourceRouteDrainReservation(
    val authorities: List<StandardSourceRouteAuthority>,
)

/** Connectivity callbacks revoke immediately; only this worker may publish a post-drain path. */
internal class StandardSourceRouteDrainOwner(
    private val timeoutMs: Long = 1_000,
    private val terminal: () -> Unit = {},
    private val executor: java.util.concurrent.ExecutorService =
        java.util.concurrent.Executors.newSingleThreadExecutor { runnable ->
            Thread(runnable, "sc-standard-source-route-drain").apply { isDaemon = true }
        },
) : AutoCloseable {
    private val lock = Any()
    private val residual = java.util.IdentityHashMap<StandardSourceRouteAuthority, Boolean>()
    private var accepting = true
    private var shutdownStarted = false
    private var poisoned = false
    private var terminalPublished = false
    init { require(timeoutMs > 0) }

    /** Must be called before the platform mutation releases ownership of these authorities. */
    fun reserve(revoked: List<StandardSourceRouteAuthority>): StandardSourceRouteDrainReservation {
        val exact = revoked.distinct()
        synchronized(lock) {
            check(accepting) { "route drain owner is closing" }
            exact.forEach {
                it.markRevoked()
                residual[it] = true
            }
        }
        return StandardSourceRouteDrainReservation(exact)
    }

    fun publish(
        reservation: StandardSourceRouteDrainReservation,
        snapshot: StandardSourcePathObservation,
        observer: ((StandardSourcePathObservation) -> Unit)?,
        stillCurrent: () -> Boolean,
    ) {
        if (!synchronized(lock) { accepting }) return
        runCatching { executor.execute {
            reservation.authorities.forEach(StandardSourceRouteAuthority::deliverRevocation)
            val drained = drainResidual(timeoutMs)
            if (!drained) publishTerminal()
            if (!stillCurrent()) return@execute
            observer?.invoke(if (drained && !synchronized(lock) { poisoned }) snapshot
            else snapshot.copy(
                preferredIdentity = null, preferredFingerprint = null,
                defaultIdentity = null, defaultFingerprint = null,
                terminalReason = StandardSourcePathTerminalReason.RouteDrainFailed))
        } }.onFailure { poisonAndPublishTerminal() }
    }

    /** Retires resources without superseding an already pending observable path transition. */
    fun retire(reservation: StandardSourceRouteDrainReservation) {
        if (!synchronized(lock) { accepting }) return
        runCatching { executor.execute {
            reservation.authorities.forEach(StandardSourceRouteAuthority::deliverRevocation)
            if (!drainResidual(timeoutMs)) publishTerminal()
        } }.onFailure { poisonAndPublishTerminal() }
    }

    private fun poisonAndPublishTerminal() {
        synchronized(lock) { poisoned = true }
        publishTerminal()
    }

    private fun publishTerminal() {
        val deliver = synchronized(lock) {
            if (terminalPublished) false else { terminalPublished = true; true }
        }
        if (deliver) terminal()
    }

    private fun drainResidual(timeoutMs: Long): Boolean {
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        val values = synchronized(lock) { residual.keys.toList() }
        var clean = true
        values.forEach { authority ->
            authority.deliverRevocation()
            val remaining = deadline - System.nanoTime()
            val drained = remaining > 0 && authority.awaitDrained(
                TimeUnit.NANOSECONDS.toMillis(remaining).coerceAtLeast(1))
            synchronized(lock) {
                if (drained) residual.remove(authority)
                else { clean = false; poisoned = true }
            }
        }
        return clean && synchronized(lock) { residual.isEmpty() }
    }

    fun closeAndReport(
        revoked: List<StandardSourceRouteAuthority>,
        timeoutMs: Long,
    ): Boolean {
        require(timeoutMs >= 0)
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        revoked.forEach(StandardSourceRouteAuthority::revoke)
        synchronized(lock) {
            revoked.forEach { residual[it] = true }
            accepting = false
            if (!shutdownStarted) { shutdownStarted = true; executor.shutdown() }
        }
        val terminated = try {
            val remaining = deadline - System.nanoTime()
            executor.awaitTermination(TimeUnit.NANOSECONDS.toMillis(remaining.coerceAtLeast(0)),
                TimeUnit.MILLISECONDS)
        } catch (_: InterruptedException) { Thread.currentThread().interrupt(); false }
        if (!terminated) return false
        val remaining = deadline - System.nanoTime()
        return drainResidual(TimeUnit.NANOSECONDS.toMillis(remaining.coerceAtLeast(0)))
    }

    override fun close() {
        check(closeAndReport(emptyList(), timeoutMs)) { "route drain owner did not drain" }
    }
}
