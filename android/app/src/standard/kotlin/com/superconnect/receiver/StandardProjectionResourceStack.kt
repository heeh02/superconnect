package com.superconnect.receiver

/** Value-free reverse-order teardown owner shared by production and host lifecycle tests. */
internal class StandardProjectionResourceStack : AutoCloseable {
    private val lock = Any()
    private var closed = false
    private val releases = ArrayDeque<() -> Unit>()

    fun own(release: () -> Unit): Boolean = synchronized(lock) {
        if (closed) return@synchronized false
        releases.addFirst(release)
        true
    }

    fun closeAndReport(): Boolean {
        val pending = synchronized(lock) {
            if (closed && releases.isEmpty()) return true
            closed = true
            releases.toList().also { releases.clear() }
        }
        val failed = pending.filter { runCatching(it).isFailure }
        synchronized(lock) { failed.asReversed().forEach(releases::addFirst) }
        return failed.isEmpty()
    }

    override fun close() { closeAndReport() }

    fun isClosed(): Boolean = synchronized(lock) { closed }
    fun isDrained(): Boolean = synchronized(lock) { closed && releases.isEmpty() }
}

/** Retains every stop continuation until the one physical resource drain completes. */
internal class StandardProjectionDrainCompletionOwner {
    private val lock = Any()
    private val waiters = mutableListOf<() -> Unit>()
    private var started = false
    private var complete = false

    /** True elects the caller that must start the physical drain. */
    fun await(waiter: () -> Unit): Boolean {
        var immediate = false
        val elected = synchronized(lock) {
            if (complete) immediate = true else waiters += waiter
            if (started || complete) false else { started = true; true }
        }
        if (immediate) runCatching(waiter)
        return elected
    }

    fun drained() {
        val callbacks = synchronized(lock) {
            if (complete) return
            complete = true
            waiters.toList().also { waiters.clear() }
        }
        callbacks.forEach { runCatching(it) }
    }
}
