package com.superconnect.receiver

/** Records the two independent close contracts before releasing a source session owner. */
internal fun standardSourceCloseAndDrain(
    close: () -> Unit,
    awaitCleanupComplete: (Long) -> Boolean,
    transportDrain: (Long) -> Boolean,
    log: (String) -> Unit,
    timeoutMs: Long,
): Boolean {
    require(timeoutMs >= 0) { "invalid source session drain timeout" }
    val deadline = System.nanoTime() +
        java.util.concurrent.TimeUnit.MILLISECONDS.toNanos(timeoutMs)
    fun remainingMs(): Long = java.util.concurrent.TimeUnit.NANOSECONDS.toMillis(
        (deadline - System.nanoTime()).coerceAtLeast(0),
    )
    close()
    val cleanupBeforeTransport = awaitCleanupComplete(remainingMs())
    val drained = transportDrain(remainingMs())
    val cleanupAfterTransport = awaitCleanupComplete(remainingMs())
    if (!cleanupBeforeTransport || !drained || !cleanupAfterTransport) {
        log("source session close outcome cleanupBefore=$cleanupBeforeTransport " +
            "transportDrain=$drained cleanupAfter=$cleanupAfterTransport")
    }
    // The first sample is diagnostic only: another owner may finish cleanup while transport
    // closes. Final cleanup and transport drain are the completion contract.
    return drained && cleanupAfterTransport
}

internal fun standardSourceCleanupFailureLogger(log: (String) -> Unit): (String, Throwable) -> Unit =
    { resource, error ->
        log("source session cleanup failed resource=$resource class=${error.javaClass.simpleName}")
    }
