package com.superconnect.receiver

internal fun standardSourceAcquireSessionRuntime(
    reducer: () -> SessionReducer,
    deadline: () -> StandardSourceSessionDeadlineOwner,
    validateReducer: (SessionReducer) -> Unit = {},
    closeReducer: (SessionReducer) -> Unit = SessionReducer::close,
    closeDeadline: (StandardSourceSessionDeadlineOwner) -> Unit = StandardSourceSessionDeadlineOwner::close,
    publish: (SessionReducer, StandardSourceSessionDeadlineOwner) ->
        Pair<SessionReducer, StandardSourceSessionDeadlineOwner> = { first, second ->
            Pair(first, second)
        },
): Pair<SessionReducer, StandardSourceSessionDeadlineOwner> {
    var first: SessionReducer? = null
    var second: StandardSourceSessionDeadlineOwner? = null
    return try {
        val ownedFirst = reducer()
        first = ownedFirst
        validateReducer(ownedFirst)
        second = deadline()
        publish(ownedFirst, second)
    } catch (error: Throwable) {
        standardSourceRollbackConstruction(second, closeDeadline, error)
        standardSourceRollbackConstruction(first, closeReducer, error)
        throw error
    }
}

internal data class StandardSourcePublishedSnapshot(
    val revision: Long,
    val value: StandardSourceSessionSnapshot,
)

internal fun standardSourceRollbackSessionConstruction(
    dispatcher: StandardSourceSessionDispatch,
    transport: StandardSourceDialTransport,
    error: Throwable,
) {
    val release = {
        check(dispatcher.deliver(null, false, close = true, cleanup = true)) {
            "Session construction resources did not drain"
        }
        check(transport.closeAndDrain(1_250L)) { "Session construction transport did not drain" }
    }
    runCatching(release).exceptionOrNull()?.let { failure ->
        error.addSuppressed(failure)
        StandardSourceRecoveryDrain.quarantineConstruction(dispatcher, release)
    }
}

internal class StandardSourceSessionDispatch(
    private val closeTransport: () -> Unit,
    private val closeDeadline: () -> Unit,
    private val closeMedia: () -> Unit,
    private val closeCapability: () -> Unit,
    private val closeReducer: () -> Unit,
    private val snapshotObserver: () -> ((StandardSourceSessionSnapshot) -> Unit)?,
    private val keyframeObserver: () -> (() -> Unit)?,
    private val sessionLock: Any = Any(),
    private val closeRequested: () -> Boolean = { false },
    private val clearCloseRequested: () -> Unit = {},
    private val cleanupRequested: () -> Boolean = { false },
    private val keyframeRequested: () -> Boolean = { false },
    private val clearKeyframeRequested: () -> Unit = {},
    private val cleanupFailure: (String, Throwable) -> Unit = { _, _ -> },
) {
    private enum class CleanupState { Open, Closing, Closed }
    private val deliveryLock = Object()
    private var deliveredRevision = 0L
    private val pendingDeliveries = ArrayDeque<() -> Unit>()
    private var drainingDeliveries = false
    private var cleanupInProgress = false
    private var cleanupThread: Thread? = null
    private val cleanupStates = Array(4) { CleanupState.Open }
    private val cleanupActions = arrayOf(
        "media" to closeMedia,
        "capability" to closeCapability,
        "deadline" to closeDeadline,
        "reducer" to closeReducer,
    )

    private var nextSnapshotRevision = 0L
    private var pendingSnapshot: StandardSourcePublishedSnapshot? = null

    fun publish(value: StandardSourceSessionSnapshot) = synchronized(sessionLock) {
        check(nextSnapshotRevision < Long.MAX_VALUE) { "source snapshot revision exhausted" }
        nextSnapshotRevision += 1
        pendingSnapshot = StandardSourcePublishedSnapshot(nextSnapshotRevision, value)
    }

    fun dispatch(action: () -> Unit) {
        var snapshot: StandardSourcePublishedSnapshot? = null
        var close = false
        var cleanup = false
        var keyframe = false
        synchronized(sessionLock) {
            action()
            close = closeRequested()
            clearCloseRequested()
            cleanup = cleanupRequested()
            snapshot = pendingSnapshot
            pendingSnapshot = null
            keyframe = keyframeRequested()
            clearKeyframeRequested()
        }
        deliver(snapshot, keyframe, close, cleanup)
    }

    fun deliver(
        snapshot: StandardSourcePublishedSnapshot?,
        keyframe: Boolean,
        close: Boolean,
        cleanup: Boolean,
    ): Boolean {
        val drainDeliveries = synchronized(deliveryLock) {
            snapshot?.takeIf { it.revision > deliveredRevision }?.let { published ->
                deliveredRevision = published.revision
                pendingDeliveries.addLast {
                    runCatching { snapshotObserver()?.invoke(published.value) }
                }
            }
            if (keyframe) pendingDeliveries.addLast {
                runCatching { keyframeObserver()?.invoke() }
            }
            if (pendingDeliveries.isNotEmpty() && !drainingDeliveries) {
                drainingDeliveries = true; true
            } else false
        }
        if (drainDeliveries) drainDeliveries()
        if (close || cleanup) runCatching(closeTransport)
        if (cleanup) runCleanup()
        return cleanupComplete()
    }

    private fun runCleanup() {
        val claimed = synchronized(deliveryLock) {
            if (cleanupInProgress) false else {
                cleanupInProgress = true
                cleanupThread = Thread.currentThread()
                true
            }
        }
        if (!claimed) return
        try {
            cleanupActions.indices.forEach(::closeResource)
        } finally {
            synchronized(deliveryLock) {
                cleanupInProgress = false
                cleanupThread = null
                deliveryLock.notifyAll()
            }
        }
    }

    private fun drainDeliveries() {
        while (true) {
            val delivery = synchronized(deliveryLock) {
                pendingDeliveries.removeFirstOrNull() ?: run {
                    drainingDeliveries = false; null
                }
            } ?: return
            delivery()
        }
    }

    private fun closeResource(index: Int) {
        val claimed = synchronized(deliveryLock) {
            if (cleanupStates[index] != CleanupState.Open) false else {
                cleanupStates[index] = CleanupState.Closing; true
            }
        }
        if (!claimed) return
        val (name, action) = cleanupActions[index]
        val result = runCatching(action)
        result.exceptionOrNull()?.let { cleanupFailure(name, it) }
        val success = result.isSuccess
        synchronized(deliveryLock) {
            cleanupStates[index] = if (success) CleanupState.Closed else CleanupState.Open
        }
    }

    fun cleanupComplete(): Boolean = synchronized(deliveryLock) {
        cleanupStates.all { it == CleanupState.Closed }
    }

    fun awaitCleanupComplete(timeoutMs: Long): Boolean {
        require(timeoutMs >= 0) { "invalid session cleanup timeout" }
        val deadline = System.nanoTime() +
            java.util.concurrent.TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        synchronized(deliveryLock) {
            while (true) {
                if (cleanupStates.all { it == CleanupState.Closed }) return true
                if (!cleanupInProgress || cleanupThread === Thread.currentThread()) return false
                val remaining = java.util.concurrent.TimeUnit.NANOSECONDS.toMillis(
                    (deadline - System.nanoTime()).coerceAtLeast(0),
                )
                if (remaining <= 0) return false
                try {
                    deliveryLock.wait(remaining)
                } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return false
                }
            }
        }
    }
}
