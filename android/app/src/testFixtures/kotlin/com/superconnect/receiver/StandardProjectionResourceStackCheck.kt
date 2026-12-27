package com.superconnect.receiver

import java.util.concurrent.CountDownLatch
import java.util.concurrent.ConcurrentLinkedQueue
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

private class TransitionKey(val token: Long) {
    @Volatile var current = true
}

private class TransitionEncoder(
    private val prepareStarted: CountDownLatch? = null,
    private val releasePrepare: CountDownLatch? = null,
    private val closeStarted: CountDownLatch? = null,
    private val releaseClose: CountDownLatch? = null,
) : AutoCloseable {
    private val firstClose = AtomicBoolean(true)
    val closeCalls = AtomicInteger(0)
    fun prepare(): String {
        prepareStarted?.countDown()
        releasePrepare?.await()
        return "surface"
    }
    fun synchronize(): Boolean = true
    override fun close() {
        closeCalls.incrementAndGet()
        if (firstClose.compareAndSet(true, false)) {
            closeStarted?.countDown()
            releaseClose?.await()
        }
    }
}

private class TransitionTimeout(val delayMs: Long, private val action: () -> Unit) {
    private val live = AtomicBoolean(true)
    fun fire(): Boolean {
        if (!live.compareAndSet(true, false)) return false
        action()
        return true
    }
    fun cancel() { live.set(false) }
}

private fun transitionOwner(
    executor: java.util.concurrent.ExecutorService,
    posts: ConcurrentLinkedQueue<() -> Unit>,
    failures: MutableList<String>,
    timeouts: ConcurrentLinkedQueue<TransitionTimeout>? = null,
): StandardProjectionEncoderTransitionOwner<TransitionKey, TransitionEncoder, String> =
    StandardProjectionEncoderTransitionOwner(
        execute = { task -> executor.execute(task) },
        post = posts::add,
        schedule = { delayMs, action ->
            val timeout = TransitionTimeout(delayMs, action)
            timeouts?.add(timeout)
            timeout::cancel
        },
        sameKey = { left, right -> left === right },
        invalidate = { it.current = false },
        stopping = { false },
        fatal = failures::add,
    )

private fun drainOwnerPosts(posts: ConcurrentLinkedQueue<() -> Unit>) {
    while (true) (posts.poll() ?: return).invoke()
}

private fun pumpOwnerUntil(
    posts: ConcurrentLinkedQueue<() -> Unit>,
    message: String,
    condition: () -> Boolean,
) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
    while (!condition()) {
        posts.poll()?.invoke() ?: Thread.yield()
        check(System.nanoTime() < deadline) { message }
    }
    drainOwnerPosts(posts)
}

private fun cancellationBetweenPhysicalEncoderCalls() {
    val stages = listOf("create", "configure", "surface", "start")
    fun probe(blockAt: String, expire: Boolean) {
        val entered = CountDownLatch(1)
        val release = CountDownLatch(1)
        val calls = ConcurrentLinkedQueue<String>()
        val threads = ConcurrentLinkedQueue<Thread>()
        fun call(name: String) {
            calls.add(name)
            threads.add(Thread.currentThread())
            if (name == blockAt) {
                entered.countDown()
                check(release.await(3, TimeUnit.SECONDS))
            }
        }
        val executor = Executors.newSingleThreadExecutor()
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val timeouts = ConcurrentLinkedQueue<TransitionTimeout>()
        val failures = mutableListOf<String>()
        val results = mutableListOf<Boolean>()
        val gate = StandardSourceEncoderGenerationGate(401)
        val completion = StandardProjectionEncoderCompletion(results::add)
        val owner = StandardProjectionEncoderTransitionOwner<
            StandardSourceEncoderGenerationGate, StandardProjectionEncoderResources<String, String>, String>(
            execute = { task -> executor.execute(task) },
            post = posts::add,
            schedule = { delay, action -> TransitionTimeout(delay, action).also(timeouts::add)::cancel },
            sameKey = { left, right -> left === right },
            invalidate = StandardSourceEncoderGenerationGate::cancel,
            stopping = { false },
            fatal = failures::add,
        )
        val resources = StandardProjectionEncoderResources<String, String>(
            { call("stop") }, { call("release codec") }, { call("release surface") },
        )
        owner.prepare(StandardProjectionTransitionPrepare(
            gate, gate.token, gate::isCurrent, { resources }, { owned ->
                try {
                    owned.prepare(
                        pending = { !completion.isResolved() && !gate.isCancelled() },
                        create = { call("create"); "codec" },
                        configure = { call("configure") },
                        inputSurface = { call("surface"); "surface" },
                        start = { call("start") },
                        stage = {},
                    ).second
                } catch (error: Throwable) {
                    check(owned.closeAndReport())
                    throw error
                }
            }, completion,
        ))
        val before = stages.take(stages.indexOf(blockAt) + 1)
        try {
            check(entered.await(2, TimeUnit.SECONDS))
            val timeout = timeouts.single()
            check(timeout.delayMs == 10_000L)
            if (expire) check(timeout.fire()) else owner.abort()
            check(!timeout.fire() && gate.isCancelled() && results == listOf(false))
            check(calls.toList() == before && !owner.acceptsOutput(gate.token)) {
                "stop released a codec while its physical worker was still blocked"
            }
        } finally {
            release.countDown()
            executor.shutdown()
        }
        check(executor.awaitTermination(2, TimeUnit.SECONDS))
        drainOwnerPosts(posts)
        val cleanup = buildList {
            if (blockAt == "start") add("stop")
            add("release codec")
            if (blockAt == "surface" || blockAt == "start") add("release surface")
        }
        check(calls.toList() == before + cleanup && threads.distinct().size == 1) {
            "a cancelled generation entered another codec stage or released resources twice"
        }
        check(results == listOf(false) && !owner.acceptsOutput(gate.token))
        if (expire) check(failures == listOf("H.264 encoder prepare timed out"))
        else check(failures.isEmpty())
        check(resources.isDrained() && owner.closeAndReport())
        owner.clearAfterDrain()
    }
    for (stage in stages) probe(stage, expire = false)
    probe("create", expire = true)
}

fun main() {
    cancellationBetweenPhysicalEncoderCalls()
    println("ok: initial codec deadline, blocked prepare cancellation and same-worker release")
    val drainCalls = mutableListOf<String>()
    val drainCompletions = StandardProjectionDrainCompletionOwner()
    check(drainCompletions.await { drainCalls += "driversDrained" })
    check(!drainCompletions.await { drainCalls += "fallback" } && drainCalls.isEmpty()) {
        "repeated resource drain discarded or prematurely invoked its exact waiter"
    }
    drainCompletions.drained()
    check(drainCalls == listOf("driversDrained", "fallback"))
    check(!drainCompletions.await { drainCalls += "late" } &&
        drainCalls == listOf("driversDrained", "fallback", "late")) {
        "already-drained resource owner did not complete a repeated waiter immediately"
    }
    val order = mutableListOf<String>()
    val stack = StandardProjectionResourceStack()
    check(stack.own { order += "session" })
    check(stack.own { order += "projection" })
    check(stack.own { order += "callback" })
    check(stack.own { order += "encoder-codec-then-surface" })
    check(stack.own { order += "virtual-display" })
    stack.close()
    stack.close()
    check(order == listOf("virtual-display", "encoder-codec-then-surface", "callback",
        "projection", "session"))
    check(!stack.own { order += "late" })
    var fails = true
    val retrying = StandardProjectionResourceStack()
    check(retrying.own {
        order += "retryable"
        if (fails) error("synthetic projection release failure")
    })
    check(!retrying.closeAndReport() && !retrying.isDrained())
    fails = false
    check(retrying.closeAndReport() && retrying.isDrained())
    check(order.count { it == "retryable" } == 2) {
        "failed projection resource was dropped instead of quarantined for retry"
    }
    var codecStops = 0
    var codecReleases = 0
    var surfaceReleases = 0
    val encoderResources = StandardProjectionEncoderResources<String, String>(
        { codecStops += 1 },
        { codecReleases += 1; if (codecReleases == 1) error("codec release") },
        { surfaceReleases += 1; if (surfaceReleases == 1) error("surface release") },
    )
    encoderResources.install("codec", "surface")
    encoderResources.started()
    check(!encoderResources.closeAndReport() && !encoderResources.isDrained())
    check(!encoderResources.closeAndReport() && !encoderResources.isDrained())
    check(encoderResources.closeAndReport() && encoderResources.isDrained())
    check(codecStops == 1 && codecReleases == 2 && surfaceReleases == 2) {
        "codec/surface retry duplicated stop or dropped a failed resource"
    }
    var invalidStops = 0
    var unstartedReleases = 0
    val unstarted = StandardProjectionEncoderResources<String, String>(
        { invalidStops += 1; error("stop before MediaCodec.start") },
        { unstartedReleases += 1 },
        { surfaceReleases += 1 },
    )
    unstarted.install("configure-failed-codec", null)
    check(unstarted.closeAndReport() && invalidStops == 0 && unstartedReleases == 1) {
        "configure/start failure retried an invalid MediaCodec.stop instead of release"
    }
    var unregisters = 0
    val callbacks = StandardSourceCallbackRegistrations<String> {
        unregisters += 1
        if (unregisters == 1) error("synthetic unregister failure")
    }
    callbacks.registered("callback")
    check(!callbacks.closeAndReport())
    check(callbacks.closeAndReport() && unregisters == 2) {
        "failed NetworkCallback unregister was dropped or duplicated"
    }
    var innerFails = true
    val inner = StandardProjectionResourceStack().also { stack ->
        check(stack.own { if (innerFails) error("nested encoder release") })
    }
    val outer = StandardProjectionResourceStack().also { stack ->
        check(stack.own { check(inner.closeAndReport()) { "nested stack not drained" } })
    }
    check(!outer.closeAndReport() && !outer.isDrained()) {
        "outer projection stack forgot an undrained encoder generation stack"
    }
    innerFails = false
    check(outer.closeAndReport() && inner.isDrained() && outer.isDrained())
    class RetryEncoder(private val failOnce: Boolean = false) : AutoCloseable {
        var closes = 0
        override fun close() { closes += 1; if (failOnce && closes == 1) error("retire") }
    }
    val generations = StandardProjectionEncoderGenerationOwner<RetryEncoder>()
    val old = RetryEncoder(failOnce = true); val fresh = RetryEncoder()
    check(generations.reserve(1, old) && generations.activate(1) { true })
    check(generations.reserve(2, fresh) && generations.activate(2) { true })
    check(!generations.retire() && !generations.canReserve()) {
        "failed old encoder retirement allowed unbounded generation accumulation"
    }
    check(generations.retire() && generations.canReserve() && old.closes == 2)
    check(generations.closeAndReport() && fresh.closes == 1)
    val retireStarted = CountDownLatch(1); val releaseRetire = CountDownLatch(1)
    val blockedRetirement = StandardProjectionEncoderGenerationOwner<AutoCloseable>()
    check(blockedRetirement.reserve(4, AutoCloseable {
        retireStarted.countDown(); releaseRetire.await()
    }) && blockedRetirement.activate(4) { true })
    check(blockedRetirement.reserve(5, AutoCloseable {}) &&
        blockedRetirement.activate(5) { true })
    val retireExecutor = Executors.newSingleThreadExecutor()
    var retireCompletion: Boolean? = null
    retireExecutor.execute { retireCompletion = blockedRetirement.retire() }
    check(retireStarted.await(1, TimeUnit.SECONDS))
    check(retireCompletion == null && !blockedRetirement.canReserve()) {
        "blocked retirement published activation or admitted a third encoder generation"
    }
    releaseRetire.countDown(); retireExecutor.shutdown()
    check(retireExecutor.awaitTermination(1, TimeUnit.SECONDS) && retireCompletion == true)
    check(blockedRetirement.closeAndReport())
    val closeStarted = CountDownLatch(1); val releaseClose = CountDownLatch(1)
    val backgroundCancel = StandardProjectionEncoderGenerationOwner<AutoCloseable>()
    var closeThread: Thread? = null
    check(backgroundCancel.reserve(3, AutoCloseable {
        closeThread = Thread.currentThread(); closeStarted.countDown(); releaseClose.await()
    }))
    val drainExecutor = Executors.newSingleThreadExecutor { Thread(it, "fixture-encoder-drain") }
    var drained: Boolean? = null
    drainExecutor.execute { val result = backgroundCancel.cancel(3); drained = result }
    check(closeStarted.await(1, TimeUnit.SECONDS)) { "prepared encoder close did not start" }
    var mainProcessedStop = false
    mainProcessedStop = true
    check(mainProcessedStop && closeThread !== Thread.currentThread()) {
        "prepared encoder cancellation blocked the main/stop thread"
    }
    releaseClose.countDown(); drainExecutor.shutdown()
    check(drainExecutor.awaitTermination(1, TimeUnit.SECONDS) && drained == true)
    val completionValues = mutableListOf<Boolean>()
    val exactCompletion = StandardProjectionEncoderCompletion(completionValues::add)
    check(exactCompletion.resolve(true) && !exactCompletion.resolve(false) &&
        completionValues == listOf(true)) { "encoder callback completed more than once" }
    data class DeferredTicket(val name: String, val completion: StandardProjectionEncoderCompletion)
    fun ticket(name: String, results: MutableMap<String, MutableList<Boolean>>) =
        DeferredTicket(name, StandardProjectionEncoderCompletion {
            results.getOrPut(name) { mutableListOf() }.add(it)
        })
    val deferredResults = mutableMapOf<String, MutableList<Boolean>>()
    val deferred = StandardProjectionDeferredOwner<DeferredTicket> { it.completion.resolve(false) }
    val first = ticket("first", deferredResults); val second = ticket("second", deferredResults)
    val current = ticket("current", deferredResults)
    deferred.replace(first); deferred.replace(second); deferred.replace(current)
    check(deferredResults == mapOf("first" to mutableListOf(false),
        "second" to mutableListOf(false)) && deferred.peek() === current) {
        "deferred prepare replacement did not reject superseded callbacks exactly once"
    }
    deferred.cancel { it.name == "stale" }
    check(deferred.take() === current && deferredResults["current"] == null)
    check(current.completion.resolve(true) && deferredResults["current"] == listOf(true))
    val prepareStarted = CountDownLatch(1); val releasePrepare = CountDownLatch(1)
    val ownerPosts = ConcurrentLinkedQueue<() -> Unit>()
    val prepareExecutor = Executors.newSingleThreadExecutor { Thread(it, "fixture-encoder-prepare") }
    val async = StandardProjectionAsyncOperationRunner(
        execute = { task -> prepareExecutor.execute(task) },
        post = ownerPosts::add,
    )
    val prepareCallbacks = AtomicInteger(0)
    var prepareResult: String? = null
    async.submit({
        prepareStarted.countDown(); releasePrepare.await(); "surface"
    }) { result ->
        prepareCallbacks.incrementAndGet(); prepareResult = result.getOrThrow()
    }
    check(prepareStarted.await(1, TimeUnit.SECONDS)) { "blocking prepare did not start" }
    mainProcessedStop = false; mainProcessedStop = true
    check(mainProcessedStop && prepareResult == null && ownerPosts.isEmpty()) {
        "blocking MediaCodec prepare occupied the owner/main thread"
    }
    releasePrepare.countDown(); prepareExecutor.shutdown()
    check(prepareExecutor.awaitTermination(1, TimeUnit.SECONDS))
    check(ownerPosts.size == 1); ownerPosts.remove().invoke()
    check(prepareResult == "surface" && prepareCallbacks.get() == 1 && ownerPosts.isEmpty()) {
        "async prepare did not return one exact owner-thread completion"
    }
    run {
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val failures = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val owner = transitionOwner(executor, posts, failures)
        val started = CountDownLatch(1); val release = CountDownLatch(1)
        val key = TransitionKey(11); val values = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            key, key.token, { key.current },
            { TransitionEncoder(started, release) }, TransitionEncoder::prepare,
            StandardProjectionEncoderCompletion(values::add),
        ))
        check(started.await(1, TimeUnit.SECONDS)) { "transition prepare did not block" }
        owner.abort()
        check(values == listOf(false)) { "stop did not reject blocked prepare immediately" }
        release.countDown(); executor.shutdown()
        check(executor.awaitTermination(1, TimeUnit.SECONDS))
        drainOwnerPosts(posts)
        check(values == listOf(false) && failures.isEmpty()) {
            "late blocked prepare completion escaped the stop fence"
        }
        check(owner.closeAndReport())
        owner.clearAfterDrain()
    }
    run {
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val timeouts = ConcurrentLinkedQueue<TransitionTimeout>()
        val failures = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val owner = transitionOwner(executor, posts, failures, timeouts)
        val started = CountDownLatch(1); val release = CountDownLatch(1)
        val key = TransitionKey(12); val values = mutableListOf<Boolean>()
        val ownerCallbacks = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            key, key.token, { key.current },
            { TransitionEncoder(started, release) }, TransitionEncoder::prepare,
            StandardProjectionEncoderCompletion(values::add),
            onOwnerCallback = ownerCallbacks::add,
        ))
        check(started.await(1, TimeUnit.SECONDS) && timeouts.remove().fire())
        check(values == listOf(false) && failures == listOf("H.264 encoder prepare timed out")) {
            "prepare timeout did not publish one fail-closed result"
        }
        release.countDown(); executor.shutdown()
        check(executor.awaitTermination(1, TimeUnit.SECONDS)); drainOwnerPosts(posts)
        check(values == listOf(false) && failures.size == 1 && ownerCallbacks == listOf(true)) {
            "late prepare completion escaped its exact timeout fence"
        }
        check(owner.closeAndReport()); owner.clearAfterDrain()
    }
    run {
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val failures = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val owner = transitionOwner(executor, posts, failures)
        val closeStarted = CountDownLatch(1); val releaseClose = CountDownLatch(1)
        val old = TransitionKey(21); val oldValues = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            old, old.token, { old.current },
            { TransitionEncoder(closeStarted = closeStarted, releaseClose = releaseClose) },
            TransitionEncoder::prepare, StandardProjectionEncoderCompletion(oldValues::add),
        ))
        pumpOwnerUntil(posts, "old prepare did not complete") { oldValues == listOf(true) }
        owner.cancel(old, old.token)
        check(closeStarted.await(1, TimeUnit.SECONDS)) { "transition cancel did not block" }
        val replaced = TransitionKey(22); val replacedValues = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            replaced, replaced.token, { replaced.current }, { TransitionEncoder() },
            TransitionEncoder::prepare, StandardProjectionEncoderCompletion(replacedValues::add),
        ))
        val current = TransitionKey(23); val currentValues = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            current, current.token, { current.current }, { TransitionEncoder() },
            TransitionEncoder::prepare, StandardProjectionEncoderCompletion(currentValues::add),
        ))
        check(replacedValues == listOf(false) && currentValues.isEmpty()) {
            "deferred replacement was not exact while cancel remained blocked"
        }
        releaseClose.countDown()
        pumpOwnerUntil(posts, "current deferred prepare did not resume after cancel proof") {
            currentValues == listOf(true)
        }
        check(replacedValues == listOf(false) && failures.isEmpty())
        owner.abort(); executor.shutdown()
        check(executor.awaitTermination(1, TimeUnit.SECONDS)); drainOwnerPosts(posts)
        check(owner.closeAndReport()); owner.clearAfterDrain()
    }
    run {
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val failures = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val timers = ConcurrentLinkedQueue<TransitionTimeout>()
        val owner = transitionOwner(executor, posts, failures, timers)
        val retireStarted = CountDownLatch(1); val releaseRetire = CountDownLatch(1)
        val old = TransitionKey(31); val oldPrepared = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            old, old.token, { old.current },
            { TransitionEncoder(closeStarted = retireStarted, releaseClose = releaseRetire) },
            TransitionEncoder::prepare, StandardProjectionEncoderCompletion(oldPrepared::add),
        ))
        pumpOwnerUntil(posts, "retirement fixture old prepare failed") {
            oldPrepared == listOf(true)
        }
        val oldActive = mutableListOf<Boolean>()
        owner.activate(old, old.token, { old.current },
            StandardProjectionEncoderCompletion(oldActive::add), TransitionEncoder::synchronize) { true }
        pumpOwnerUntil(posts, "retirement fixture old activation failed") {
            oldActive == listOf(true)
        }
        val fresh = TransitionKey(32); val freshPrepared = mutableListOf<Boolean>()
        owner.prepare(StandardProjectionTransitionPrepare(
            fresh, fresh.token, { fresh.current }, { TransitionEncoder() },
            TransitionEncoder::prepare, StandardProjectionEncoderCompletion(freshPrepared::add),
        ))
        pumpOwnerUntil(posts, "retirement fixture fresh prepare failed") {
            freshPrepared == listOf(true)
        }
        val freshActive = mutableListOf<Boolean>()
        owner.activate(fresh, fresh.token, { fresh.current },
            StandardProjectionEncoderCompletion(freshActive::add), TransitionEncoder::synchronize) { true }
        pumpOwnerUntil(posts, "old retirement did not block") { retireStarted.count == 0L }
        check(timers.map { it.delayMs } == listOf(10_000L, 2_000L, 2_000L, 2_000L, 2_000L)) {
            "the initial codec allowance changed activation, replacement or retirement deadlines"
        }
        drainOwnerPosts(posts)
        check(freshActive.isEmpty()) {
            "new generation reported success before old encoder retirement proof"
        }
        owner.encoderFailed(old, "late retired encoder failure")
        check(failures.isEmpty()) {
            "stale retired encoder failure escaped its exact generation fence"
        }
        releaseRetire.countDown()
        pumpOwnerUntil(posts, "fresh generation did not complete after retirement proof") {
            freshActive == listOf(true)
        }
        check(failures.isEmpty())
        owner.abort(); executor.shutdown()
        check(executor.awaitTermination(1, TimeUnit.SECONDS)); drainOwnerPosts(posts)
        check(owner.closeAndReport()); owner.clearAfterDrain()
    }
    run {
        val posts = ConcurrentLinkedQueue<() -> Unit>()
        val failures = mutableListOf<String>()
        val executor = Executors.newSingleThreadExecutor()
        val owner = transitionOwner(executor, posts, failures)
        val encoders = mutableListOf<TransitionEncoder>()
        repeat(12) { index ->
            val key = TransitionKey(100L + index)
            val prepared = mutableListOf<Boolean>()
            owner.prepare(StandardProjectionTransitionPrepare(
                key, key.token, { key.current },
                { TransitionEncoder().also(encoders::add) }, TransitionEncoder::prepare,
                StandardProjectionEncoderCompletion(prepared::add),
            ))
            pumpOwnerUntil(posts, "multi-generation prepare did not complete") {
                prepared == listOf(true)
            }
            val activated = mutableListOf<Boolean>()
            owner.activate(key, key.token, { key.current },
                StandardProjectionEncoderCompletion(activated::add),
                TransitionEncoder::synchronize) { true }
            pumpOwnerUntil(posts, "multi-generation activation did not complete") {
                activated == listOf(true)
            }
        }
        owner.abort(); executor.shutdown()
        check(executor.awaitTermination(1, TimeUnit.SECONDS)); drainOwnerPosts(posts)
        check(owner.closeAndReport() && failures.isEmpty())
        check(encoders.size == 12 && encoders.all { it.closeCalls.get() == 1 }) {
            "retired encoders were retained or closed again by an accumulating resource owner"
        }
        owner.clearAfterDrain()
    }
    val terminal = StandardProjectionTerminal()
    terminal.fail("codec fatal")
    terminal.stop("cleanup")
    check(terminal.take() == StandardProjectionStatus(StandardProjectionPhase.Failed, "codec fatal"))
    val stopped = StandardProjectionTerminal()
    stopped.stop("explicit")
    stopped.fail("late failure")
    check(stopped.take() == StandardProjectionStatus(StandardProjectionPhase.Stopped, "explicit"))
    check(StandardSourceConnectionTerminal.UserCancelled.toProjectionTerminalPhase() ==
        StandardProjectionPhase.Stopped) {
        "canonical remote Stop was projected as a failed MediaProjection session"
    }
    StandardSourceConnectionTerminal.entries.filterNot {
        it == StandardSourceConnectionTerminal.UserCancelled }.forEach { reason ->
        check(reason.toProjectionTerminalPhase() == StandardProjectionPhase.Failed) {
            "$reason terminal was projected as a normal Stop"
        }
    }
    val remoteStop = StandardSourceRecoverySnapshot(
        1, StandardSourceRecoveryPhase.Terminal, null, null, null, null, "peer stopped",
        StandardSourceConnectionTerminal.UserCancelled).toProjectionTerminalDecision()
    check(remoteStop == (StandardProjectionPhase.Stopped to "peer stopped"))
    val recoveryExpired = StandardSourceRecoverySnapshot(
        1, StandardSourceRecoveryPhase.Terminal, null, null, null, null, null,
        StandardSourceConnectionTerminal.RecoveryWindowExpired).toProjectionTerminalDecision()
    check(recoveryExpired == (StandardProjectionPhase.Failed to "source recovery terminal"))
    check(StandardProjectionDiagnostics.stopCategory("H.264 encoder prepare timed out") ==
        "encoder_prepare_timeout")
    check(StandardProjectionDiagnostics.stopCategory("system projection revoked") ==
        "system_projection_revoked")
    println("ok: projection resources stop once in strict reverse acquisition order")
    println("ok: projection publishes one failure terminal without cleanup overwrite")
}
