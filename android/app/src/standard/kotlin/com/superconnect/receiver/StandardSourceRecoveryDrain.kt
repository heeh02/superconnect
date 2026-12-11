package com.superconnect.receiver

import java.util.IdentityHashMap
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit

/** Process-wide single-owner arbiter and quarantine for every Activity, handoff and FGS drain. */
internal object StandardSourceRecoveryDrain {
    private data class Entry(
        var running: Boolean = false,
        var releaseLease: Boolean = true,
        val callbacks: MutableList<(Boolean) -> Unit> = mutableListOf(),
    )

    private val lock = Any()
    private val executor = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "sc-standard-source-detached-drain").apply { isDaemon = true }
    }
    private val retained = IdentityHashMap<StandardSourceConnectionRecoveryOwner, Entry>()
    private val construction = IdentityHashMap<Any, () -> Unit>()
    private var current: StandardSourceConnectionRecoveryOwner? = null

    /** Claims the sole process recovery slot; the same owner may cross Activity -> FGS. */
    fun claim(owner: StandardSourceConnectionRecoveryOwner): Boolean = synchronized(lock) {
        if (current === owner) return@synchronized true
        if (current != null || retained.isNotEmpty() || construction.isNotEmpty()) return@synchronized false
        current = owner
        true
    }

    fun hasOwner(): Boolean = synchronized(lock) {
        current != null || retained.isNotEmpty() || construction.isNotEmpty()
    }
    fun isCurrent(owner: StandardSourceConnectionRecoveryOwner): Boolean =
        synchronized(lock) { current === owner }

    /** Drains a claimed owner. False attempts stay strongly retained and block every new claim. */
    fun submit(owner: StandardSourceConnectionRecoveryOwner, complete: (Boolean) -> Unit = {}) {
        enqueue(owner, releaseLease = true, complete)
    }

    /** FGS keeps the process lease after owner drain until projection resources also drain. */
    fun submitHoldingLease(
        owner: StandardSourceConnectionRecoveryOwner,
        complete: (Boolean) -> Unit,
    ) { enqueue(owner, releaseLease = false, complete) }

    fun releaseLease(owner: StandardSourceConnectionRecoveryOwner) = synchronized(lock) {
        check(!retained.containsKey(owner)) { "cannot release a live recovery owner" }
        if (current === owner) current = null
    }

    /** Drains a never-accepted contender without replacing the active owner. */
    fun discard(owner: StandardSourceConnectionRecoveryOwner, complete: (Boolean) -> Unit = {}) {
        enqueue(owner, releaseLease = true, complete)
    }

    /** Retains a resource acquired before RecoveryOwner publication and blocks process admission. */
    fun quarantineConstruction(owner: Any, release: () -> Unit) {
        val schedule = synchronized(lock) {
            if (construction.containsKey(owner)) false else {
                construction[owner] = release; true
            }
        }
        if (schedule) executor.execute { attemptConstruction(owner) }
    }

    private fun enqueue(
        owner: StandardSourceConnectionRecoveryOwner,
        releaseLease: Boolean,
        complete: (Boolean) -> Unit,
    ) {
        val schedule = synchronized(lock) {
            val entry = retained.getOrPut(owner) { Entry() }
            entry.releaseLease = entry.releaseLease && releaseLease
            entry.callbacks += complete
            if (entry.running) false else { entry.running = true; true }
        }
        if (schedule) executor.execute { attempt(owner) }
    }

    private fun attempt(owner: StandardSourceConnectionRecoveryOwner) {
        val drained = runCatching { owner.stopAndDrain(DRAIN_SLICE_MS) }.getOrDefault(false)
        if (!drained) {
            executor.schedule({ attempt(owner) }, RETRY_DELAY_MS,
                TimeUnit.MILLISECONDS)
            return
        }
        val callbacks = synchronized(lock) {
            val removed = retained.remove(owner)
            if (removed?.releaseLease == true && current === owner) current = null
            removed?.callbacks?.toList().orEmpty()
        }
        callbacks.forEach { callback -> runCatching { callback(true) } }
    }

    private fun attemptConstruction(owner: Any) {
        val release = synchronized(lock) { construction[owner] } ?: return
        if (runCatching(release).isFailure) {
            executor.schedule({ attemptConstruction(owner) }, RETRY_DELAY_MS, TimeUnit.MILLISECONDS)
            return
        }
        synchronized(lock) { construction.remove(owner) }
    }

    internal fun retainedForTesting(owner: StandardSourceConnectionRecoveryOwner): Boolean =
        synchronized(lock) { retained.containsKey(owner) }

    internal fun currentForTesting(): StandardSourceConnectionRecoveryOwner? = synchronized(lock) {
        current
    }

    internal fun retainedConstructionForTesting(owner: Any): Boolean = synchronized(lock) {
        construction.containsKey(owner)
    }

    private const val DRAIN_SLICE_MS = 1_250L
    private const val RETRY_DELAY_MS = 25L
}
