package com.superconnect.receiver

internal data class StandardProjectionTransitionPrepare<K, E : AutoCloseable, S>(
    val key: K,
    val token: Long,
    val current: () -> Boolean,
    val create: () -> E,
    val prepare: (E) -> S,
    val completion: StandardProjectionEncoderCompletion,
    val onOwnerCallback: (Boolean) -> Unit = {},
)

private data class StandardProjectionTransitionActivation<K>(
    val key: K,
    val token: Long,
    val current: () -> Boolean,
    val completion: StandardProjectionEncoderCompletion,
)

/** Pure owner-thread state machine around blocking encoder generation transitions. */
internal class StandardProjectionEncoderTransitionOwner<K : Any, E : AutoCloseable, S>(
    execute: ((() -> Unit) -> Unit),
    post: ((() -> Unit) -> Unit),
    private val schedule: (Long, () -> Unit) -> (() -> Unit),
    private val sameKey: (K, K) -> Boolean,
    private val invalidate: (K) -> Unit,
    private val stopping: () -> Boolean,
    private val fatal: (String) -> Unit,
) {
    private val async = StandardProjectionAsyncOperationRunner(execute, post)
    private val generations = StandardProjectionEncoderGenerationOwner<E>()
    private var active: Pair<K, E>? = null
    private var pending: Pair<K, E>? = null
    private var pendingToken = 0L
    private var pendingSurface: S? = null
    private var cancelling: K? = null
    private var preparing: StandardProjectionTransitionPrepare<K, E, S>? = null
    private val deferred = StandardProjectionDeferredOwner<StandardProjectionTransitionPrepare<K, E, S>> {
        it.completion.resolve(false)
    }
    private var activating: StandardProjectionTransitionActivation<K>? = null
    private var retiring: StandardProjectionTransitionActivation<K>? = null
    private var prepareTimeout: (() -> Unit)? = null
    private var activateTimeout: (() -> Unit)? = null
    private var retireTimeout: (() -> Unit)? = null
    @Volatile private var activeToken = 0L
    @Volatile private var failed = false

    fun prepare(request: StandardProjectionTransitionPrepare<K, E, S>) {
        if (!request.current() || unavailable()) return reject(request)
        preparing?.takeIf { !sameKey(it.key, request.key) }?.let {
            defer(request); cancel(it.key, it.token); return
        }
        if (busy()) return defer(request)
        pending?.takeIf { !sameKey(it.first, request.key) }?.let {
            defer(request); cancel(it.first, pendingToken); return
        }
        if (pending != null || active?.let { sameKey(it.first, request.key) } == true) {
            return reject(request)
        }
        startPrepare(request)
    }

    private fun startPrepare(request: StandardProjectionTransitionPrepare<K, E, S>) {
        val created = request.create()
        if (!generations.reserve(request.token, created)) {
            async.submit({ created.close() }) { }
            reject(request)
            return
        }
        pending = request.key to created
        pendingToken = request.token
        preparing = request
        // Codec service discovery and first creation can block for several seconds on a cold
        // device. Keep replacements under the shorter live-session deadline.
        val budgetMs = if (active == null) INITIAL_PREPARE_TIMEOUT_MS else REPLACE_TIMEOUT_MS
        prepareTimeout = schedule(budgetMs) {
            if (preparing === request && request.completion.resolve(false)) {
                preparing = null
                invalidate(request.key)
                cancel(request.key, request.token)
                failTransition("H.264 encoder prepare timed out")
            }
        }
        async.submit({ request.prepare(created) }) { result ->
            finishPrepare(request, created, result)
        }
    }

    private fun finishPrepare(request: StandardProjectionTransitionPrepare<K, E, S>, created: E,
        result: Result<S>) {
        runCatching { request.onOwnerCallback(result.isSuccess) }
        if (preparing !== request) { request.completion.resolve(false); return }
        preparing = null
        clearPrepareTimeout()
        val valid = request.current() && !unavailable() && pending?.second === created &&
            !request.completion.isResolved()
        if (result.isSuccess && valid) {
            pendingSurface = result.getOrThrow()
            request.completion.resolve(true)
            return
        }
        val shouldFail = request.current()
        invalidate(request.key)
        request.completion.resolve(false)
        cancel(request.key, request.token)
        result.exceptionOrNull()?.let { if (shouldFail) {
            failTransition("H.264 encoder prepare failed: ${it.javaClass.simpleName}")
        } }
    }

    fun activate(key: K, token: Long, current: () -> Boolean,
        completion: StandardProjectionEncoderCompletion, synchronize: (E) -> Boolean,
        install: (S) -> Boolean) {
        val fresh = pending?.takeIf { sameKey(it.first, key) }?.second
        val surface = pendingSurface
        if (fresh == null || surface == null || !current() || unavailable() ||
            activating != null || retiring != null) {
            completion.resolve(false)
            return
        }
        val request = StandardProjectionTransitionActivation(key, token, current, completion)
        activating = request
        activateTimeout = schedule(ACTIVATE_TIMEOUT_MS) {
            if (activating === request && completion.resolve(false)) {
                activating = null
                invalidate(key)
                cancel(key, token)
                failTransition("fresh encoder sync request timed out")
            }
        }
        async.submit({ synchronize(fresh) }) { result ->
            finishActivation(request, fresh, surface, result.getOrDefault(false), install)
        }
    }

    private fun finishActivation(request: StandardProjectionTransitionActivation<K>, fresh: E,
        surface: S, synchronized: Boolean, install: (S) -> Boolean) {
        if (activating !== request) { request.completion.resolve(false); return }
        activating = null
        clearActivateTimeout()
        if (!synchronized || !request.current() || unavailable() || pending?.second !== fresh) {
            request.completion.resolve(false)
            cancel(request.key, request.token)
            return
        }
        var installed = false
        val published = generations.activate(request.token) {
            installed = runCatching { install(surface) }.getOrDefault(false)
            installed
        }
        if (!published || !installed) {
            request.completion.resolve(false)
            cancel(request.key, request.token)
            return
        }
        activeToken = request.token
        val previous = active
        active = request.key to fresh
        pending = null
        pendingToken = 0
        pendingSurface = null
        if (previous == null) {
            request.completion.resolve(true)
            resume()
            return
        }
        retiring = request
        retireTimeout = schedule(RETIRE_TIMEOUT_MS) {
            if (retiring === request && request.completion.resolve(false)) {
                invalidate(request.key)
                failTransition("old encoder generation drain timed out")
            }
        }
        async.submit(generations::retire) { result ->
            finishRetirement(request, result.getOrDefault(false))
        }
    }

    private fun finishRetirement(request: StandardProjectionTransitionActivation<K>, drained: Boolean) {
        if (retiring !== request) return
        retiring = null
        clearRetireTimeout()
        val valid = drained && request.current() &&
            active?.let { sameKey(it.first, request.key) } == true && !unavailable()
        request.completion.resolve(valid)
        if (!drained && request.current()) {
            failTransition("old encoder generation did not drain")
            return
        }
        resume()
    }

    fun requestKeyframe(key: K, current: () -> Boolean, synchronize: (E) -> Boolean) {
        val encoder = active?.takeIf { sameKey(it.first, key) && current() && !unavailable() }
            ?.second ?: return
        async.submit({ synchronize(encoder) }) { }
    }

    fun cancel(key: K, token: Long) {
        invalidate(key)
        deferred.cancel { sameKey(it.key, key) }
        preparing?.takeIf { sameKey(it.key, key) }?.let {
            preparing = null
            clearPrepareTimeout()
            it.completion.resolve(false)
        }
        activating?.takeIf { sameKey(it.key, key) }?.let {
            activating = null
            clearActivateTimeout()
            it.completion.resolve(false)
        }
        val value = pending?.takeIf { sameKey(it.first, key) } ?: return
        if (cancelling?.let { sameKey(it, key) } == true) return
        pending = null
        pendingToken = 0
        pendingSurface = null
        cancelling = key
        async.submit({ generations.cancel(token) }) { result ->
            if (cancelling?.let { sameKey(it, key) } != true) return@submit
            if (result.getOrDefault(false)) {
                cancelling = null
                resume()
            } else failTransition("cancelled encoder generation did not drain")
        }
    }

    fun abort() {
        deferred.take()?.let(::reject)
        preparing?.let { invalidate(it.key); cancel(it.key, it.token) }
        activating?.let { invalidate(it.key); cancel(it.key, it.token) }
        pending?.let { invalidate(it.first); cancel(it.first, pendingToken) }
        retiring?.let { invalidate(it.key); it.completion.resolve(false) }
        active?.let { invalidate(it.first) }
        activeToken = 0
    }

    fun closeAndReport(): Boolean = generations.closeAndReport()

    fun clearAfterDrain() {
        deferred.take()?.let(::reject)
        preparing?.let { invalidate(it.key); reject(it) }
        activating?.let { invalidate(it.key); it.completion.resolve(false) }
        retiring?.let { invalidate(it.key); it.completion.resolve(false) }
        active = null
        pending = null
        pendingToken = 0
        pendingSurface = null
        cancelling = null
        preparing = null
        activating = null
        retiring = null
        activeToken = 0
        failed = false
        clearPrepareTimeout()
        clearActivateTimeout()
        clearRetireTimeout()
    }

    fun acceptsOutput(token: Long): Boolean = !failed && token > 0 && activeToken == token

    fun acceptsFailure(key: K): Boolean = !unavailable() &&
        (active?.let { sameKey(it.first, key) } == true ||
            pending?.let { sameKey(it.first, key) } == true)

    fun encoderFailed(key: K, reason: String) {
        if (acceptsFailure(key)) failTransition(reason)
    }

    private fun busy(): Boolean = preparing != null || activating != null ||
        cancelling != null || retiring != null || generations.hasRetiring()

    private fun unavailable(): Boolean = failed || stopping()

    private fun failTransition(reason: String) {
        if (failed) return
        failed = true
        activeToken = 0
        fatal(reason)
    }

    private fun defer(request: StandardProjectionTransitionPrepare<K, E, S>) =
        deferred.peek().let { queued ->
            if (queued == null || !sameKey(queued.key, request.key)) deferred.replace(request)
            else if (queued !== request) reject(request)
        }

    private fun reject(request: StandardProjectionTransitionPrepare<K, E, S>) {
        request.completion.resolve(false)
    }

    private fun resume() {
        if (busy()) return
        deferred.take()?.let(::prepare)
    }

    private fun clearPrepareTimeout() { prepareTimeout?.invoke(); prepareTimeout = null }
    private fun clearActivateTimeout() { activateTimeout?.invoke(); activateTimeout = null }
    private fun clearRetireTimeout() { retireTimeout?.invoke(); retireTimeout = null }

    private companion object {
        const val INITIAL_PREPARE_TIMEOUT_MS = 10_000L
        const val REPLACE_TIMEOUT_MS = 2_000L
        const val ACTIVATE_TIMEOUT_MS = 2_000L
        const val RETIRE_TIMEOUT_MS = 2_000L
    }
}
