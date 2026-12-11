package com.superconnect.receiver

/** Accounts encoder output while no fresh Ready session may receive it. */
internal class StandardSourceDetachedMediaSink(
    streamEpoch: Long = StandardSourceStreamEpoch.take(),
    private val ledger: StandardSourceMediaLedger = StandardSourceMediaLedger(streamEpoch, 1),
    private val closeLedger: () -> Unit = ledger::close,
) : AutoCloseable {
    private var sourceFrameId = 0L
    private var closed = false

    @Synchronized fun drop(unit: StandardEncodedAccessUnit): Boolean {
        if (closed || unit.bytes.isEmpty()) return false
        check(sourceFrameId < Long.MAX_VALUE) { "detached media identity exhausted" }
        sourceFrameId += 1
        val token = ledger.record(sourceFrameId, unit.bytes.size,
            (unit.presentationTimeUs / 1_000L).coerceAtLeast(1)) ?: return false
        ledger.dropped(token, StandardSourceMediaLedger.DROP_ROUTE_UNAVAILABLE)
        return false
    }

    @Synchronized fun snapshot(): StandardSourceMediaLedgerSnapshot = ledger.snapshot()

    @Synchronized override fun close() {
        if (closed) return
        closeLedger()
        closed = true
    }
}

/** Atomic AU admission plus retryable ownership of active, detached, and retiring ledgers. */
internal class StandardSourceRecoveryMediaRoute(
    private val terminal: (String) -> Unit = {},
    private val detachedFactory: () -> StandardSourceDetachedMediaSink = {
        StandardSourceDetachedMediaSink()
    },
) : AutoCloseable {
    private data class Active(
        val bindingToken: Long,
        val encoderToken: Long,
        val submit: (StandardEncodedAccessUnit) -> Boolean,
        var freshKeyframeAccepted: Boolean = false,
    )

    private val lock = Any()
    private var active: Active? = null
    private var detached: StandardSourceDetachedMediaSink? = detachedFactory()
    private val retiring = java.util.IdentityHashMap<StandardSourceDetachedMediaSink, Boolean>()
    private var closeRequested = false
    private var closed = false
    private var terminalPublished = false

    fun submit(unit: StandardEncodedAccessUnit): Boolean = synchronized(lock) {
        if (closeRequested) return false
        val route = active
        if (route == null || unit.encoderGeneration != route.encoderToken) {
            return detached?.drop(unit) ?: false
        }
        if (!route.freshKeyframeAccepted) {
            if (!unit.isKeyframe) return detached?.drop(unit) ?: false
            return route.submit(unit).also { if (it) route.freshKeyframeAccepted = true }
        }
        route.submit(unit)
    }

    fun activate(
        bindingToken: Long,
        submit: (StandardEncodedAccessUnit) -> Boolean,
    ): Boolean = activate(bindingToken, bindingToken, submit)

    fun activate(
        bindingToken: Long,
        encoderToken: Long,
        submit: (StandardEncodedAccessUnit) -> Boolean,
    ): Boolean {
        val next = detachedFactory()
        synchronized(lock) {
            check(!closeRequested && bindingToken > 0 && encoderToken > 0)
            detached?.let { retiring[it] = true }
            detached = next
            active = null
        }
        if (!drainRetiring()) {
            publishTerminal("detached media ledger retirement failed")
            return false
        }
        return synchronized(lock) {
            if (closeRequested) false else {
                active = Active(bindingToken, encoderToken, submit); true
            }
        }
    }

    /** Replaces only the encoder admission identity; the binding/detach identity stays stable. */
    fun replaceEncoder(
        bindingToken: Long,
        encoderToken: Long,
        submit: (StandardEncodedAccessUnit) -> Boolean,
    ): Boolean = synchronized(lock) {
        val current = active ?: return@synchronized false
        if (closeRequested || encoderToken <= 0 || current.bindingToken != bindingToken) {
            return@synchronized false
        }
        active = Active(bindingToken, encoderToken, submit)
        true
    }

    fun detach(bindingToken: Long): Boolean = synchronized(lock) {
        val value = active ?: return false
        if (value.bindingToken != bindingToken) return false
        active = null
        true
    }

    fun accepts(bindingToken: Long): Boolean = synchronized(lock) {
        !closeRequested && active?.let {
            it.bindingToken == bindingToken && it.freshKeyframeAccepted
        } == true
    }

    fun detachedSnapshot(): StandardSourceMediaLedgerSnapshot = synchronized(lock) {
        checkNotNull(detached).snapshot()
    }

    private fun drainRetiring(): Boolean {
        val values = synchronized(lock) { retiring.keys.toList() }
        values.forEach { value ->
            if (runCatching(value::close).isSuccess) synchronized(lock) { retiring.remove(value) }
        }
        return synchronized(lock) { retiring.isEmpty() }
    }

    private fun publishTerminal(detail: String) {
        val deliver = synchronized(lock) {
            if (terminalPublished) false else { terminalPublished = true; true }
        }
        if (deliver) terminal(detail)
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closeRequested = true; active = null
            detached?.let { retiring[it] = true }; detached = null
        }
        check(drainRetiring()) { "detached media ledgers did not drain" }
        synchronized(lock) { closed = true }
    }
}
