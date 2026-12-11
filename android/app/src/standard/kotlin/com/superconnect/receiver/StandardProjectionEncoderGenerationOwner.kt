package com.superconnect.receiver

/** Idempotent boundary for callbacks crossing the codec executor and the recovery executor. */
internal class StandardProjectionEncoderCompletion(private val callback: (Boolean) -> Unit) {
    private var resolved = false

    fun resolve(value: Boolean): Boolean {
        synchronized(this) {
            if (resolved) return false
            resolved = true
        }
        callback(value)
        return true
    }

    @Synchronized fun isResolved(): Boolean = resolved
}

internal data class StandardProjectionEncoderPrepareRequest(
    val gate: StandardSourceEncoderGenerationGate,
    val recovery: StandardSourceConnectionRecoveryOwner,
    val lifecycleGeneration: ULong,
    val configuration: StandardSourceVideoConfiguration,
    val completion: StandardProjectionEncoderCompletion,
    val requestedAtNanos: Long,
)

internal data class StandardProjectionEncoderActivationRequest(
    val gate: StandardSourceEncoderGenerationGate,
    val lifecycleGeneration: ULong,
    val completion: StandardProjectionEncoderCompletion,
)

/** One exact replacement slot; superseded values are rejected exactly once. */
internal class StandardProjectionDeferredOwner<T>(private val reject: (T) -> Unit) {
    private var request: T? = null

    fun replace(value: T) {
        val previous = synchronized(this) { request.also { request = value } }
        previous?.takeIf { it !== value }?.let(reject)
    }

    fun cancel(matches: (T) -> Boolean) {
        val removed = synchronized(this) {
            request?.takeIf(matches)?.also { request = null }
        }
        removed?.let(reject)
    }

    @Synchronized fun take(): T? = request.also { request = null }
    @Synchronized fun peek(): T? = request
}

/** Runs physical work off the owner thread and returns its exact result on that thread. */
internal class StandardProjectionAsyncOperationRunner(
    private val execute: ((() -> Unit) -> Unit),
    private val post: ((() -> Unit) -> Unit),
) {
    fun <T> submit(operation: () -> T, completion: (Result<T>) -> Unit) {
        execute {
            val result = runCatching(operation)
            post { completion(result) }
        }
    }
}

/** Bounded active/pending/retiring encoder generation ownership for one physical projection. */
internal class StandardProjectionEncoderGenerationOwner<T : AutoCloseable> {
    private var active: Pair<Long, T>? = null
    private var pending: Pair<Long, T>? = null
    private var retiring: Pair<Long, T>? = null
    private var activeClosing = false
    private var pendingClosing = false
    private var retiringClosing = false

    @Synchronized fun reserve(token: Long, value: T): Boolean {
        if (token <= 0 || pending != null || retiring != null || activeClosing ||
            pendingClosing || retiringClosing || active?.first == token) return false
        pending = token to value
        return true
    }

    @Synchronized fun pending(token: Long): T? = pending?.takeIf { it.first == token }?.second

    @Synchronized fun retiring(token: Long): Boolean = retiring?.first == token
    @Synchronized fun hasRetiring(): Boolean = retiring != null || retiringClosing

    /** Publishes the new active generation before the physical surface swap. */
    @Synchronized fun activate(token: Long, swap: () -> Boolean): Boolean {
        val fresh = pending?.takeIf { it.first == token } ?: return false
        if (retiring != null || activeClosing || pendingClosing || retiringClosing) return false
        if (!swap()) return false
        retiring = active
        active = fresh
        pending = null
        return true
    }

    fun cancel(token: Long): Boolean {
        val value = synchronized(this) {
            val current = pending?.takeIf { it.first == token } ?: return true
            if (pendingClosing) return false
            pendingClosing = true; current
        }
        val clean = close(value.second)
        return synchronized(this) {
            if (pending === value) { if (clean) pending = null; pendingClosing = false }
            clean && pending !== value
        }
    }

    fun retire(): Boolean {
        val value = synchronized(this) {
            val current = retiring ?: return true
            if (retiringClosing) return false
            retiringClosing = true; current
        }
        val clean = close(value.second)
        return synchronized(this) {
            if (retiring === value) { if (clean) retiring = null; retiringClosing = false }
            clean && retiring !== value
        }
    }

    fun closeAndReport(): Boolean {
        var clean = cancel(synchronized(this) { pending?.first ?: -1 })
        clean = retire() && clean
        clean = closeActive() && clean
        return synchronized(this) {
            clean && active == null && pending == null && retiring == null &&
                !activeClosing && !pendingClosing && !retiringClosing
        }
    }

    @Synchronized fun hasPending(token: Long): Boolean = pending?.first == token
    @Synchronized fun isActive(token: Long): Boolean = active?.first == token
    @Synchronized fun canReserve(): Boolean = pending == null && retiring == null &&
        !activeClosing && !pendingClosing && !retiringClosing

    private fun closeActive(): Boolean {
        val value = synchronized(this) {
            val current = active ?: return true
            if (activeClosing) return false
            activeClosing = true; current
        }
        val clean = close(value.second)
        return synchronized(this) {
            if (active === value) { if (clean) active = null; activeClosing = false }
            clean && active !== value
        }
    }

    private fun close(value: T): Boolean = runCatching { value.close(); true }.getOrDefault(false)
}
