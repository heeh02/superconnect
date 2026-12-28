package com.superconnect.receiver

import android.content.Intent
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.CopyOnWriteArrayList

private class HandoffPlatform : StandardSourceConnectionPlatform {
    var closed = 0
    private val path = StandardSourcePathObservation(Long.MAX_VALUE, "loopback", Long.MAX_VALUE,
        "loopback")
    override fun start(observer: (StandardSourcePathObservation) -> Unit) = observer(path)
    override fun observation() = path
    override fun discoveryFingerprint() = "loopback"
    override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport? = null
    override fun close() { closed += 1 }
}

private class BlockingCloseSession : StandardSourceRecoverySession {
    override var onSnapshot: ((StandardSourceSessionSnapshot) -> Unit)? = null
    override var onKeyframeRequested: (() -> Unit)? = null
    override var onPong: ((Long) -> Unit)? = null
    override var onMediaSubmitted: (() -> Unit)? = null
    val closeEntered = CountDownLatch(1)
    val releaseClose = CountDownLatch(1)
    val started = CountDownLatch(1)
    override fun start() { started.countDown() }
    override fun snapshot() = StandardSourceSessionSnapshot(
        1, StandardSourceSessionPhase.Dialing, null, null, null,
    )
    override fun beginMedia(streamEpoch: Long, configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit) = false
    override fun submitMedia(accessUnit: StandardEncodedAccessUnit) = false
    override fun sendHeartbeat(sequence: Long) = false
    override fun evidenceSnapshot(): StandardSourceEvidenceSnapshot? = null
    override fun close() { closeEntered.countDown(); releaseClose.await() }
    override fun closeAndDrain(timeoutMs: Long): Boolean { close(); return true }
}

private class HandoffTransport : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null
    override fun connect(endpoint: StandardSourceEndpoint) = Unit
    override fun trySend(bytes: ByteArray) = true
    override fun close() = Unit
}

private fun testOwner(platform: HandoffPlatform) = StandardSourceConnectionRecoveryOwner(
    endpoint = StandardSourceEndpoint("127.0.0.1", 9),
    platform = platform,
    createSession = { error("handoff fixture must not dial") },
)

private fun awaitClosed(platform: HandoffPlatform) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
    while (platform.closed == 0 && System.nanoTime() < deadline) Thread.sleep(5)
    check(platform.closed == 1) { "detached recovery owner did not drain" }
}

private fun awaitReleased(owner: StandardSourceConnectionRecoveryOwner) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(3)
    while (StandardSourceRecoveryDrain.retainedForTesting(owner) &&
        System.nanoTime() < deadline) Thread.sleep(5)
    check(!StandardSourceRecoveryDrain.retainedForTesting(owner)) {
        "recovery owner stayed quarantined after its workers drained"
    }
}

private fun inertIntent(): Intent {
    val type = Class.forName("sun.misc.Unsafe")
    val field = type.getDeclaredField("theUnsafe").apply { isAccessible = true }
    return type.getMethod("allocateInstance", Class::class.java)
        .invoke(field.get(null), Intent::class.java) as Intent
}

private val permissionTarget = StandardSourceTarget("test", "test", "127.0.0.1", 9)

private fun combinedLeaseCoversProjectionResourceDrain() {
    val owner = testOwner(HandoffPlatform())
    check(StandardSourceRecoveryDrain.claim(owner))
    val handoff = StandardProjectionHandoff
    val posted = CopyOnWriteArrayList<StandardProjectionStatus>()
    val first = StandardProjectionStatusObserver { posted += it }
    check(handoff.registerObserver(first) == null)
    val id = handoff.publish(StandardProjectionRequest(0, inertIntent(), owner))
    val starting = posted.single()
    var stops = 0
    check(handoff.consume(id, StandardProjectionStopOwner { stops++ }) != null)
    val streaming = StandardProjectionStatus(StandardProjectionPhase.Streaming)
    handoff.update(id, streaming)
    check(handoff.accepts(first, streaming) && !handoff.accepts(first, starting))
    check(!handoff.accepts(first, streaming.copy()))
    handoff.stopCurrent("explicit stop")
    handoff.stopCurrent("repeated stop")
    val stopping = posted.last()
    check(stopping.phase == StandardProjectionPhase.Stopping && !stopping.isTerminal)
    check(stops == 1 && handoff.hasCurrent() && !handoff.accepts(first, streaming))
    check(handoff.accepts(first, stopping))
    handoff.unregisterObserver(first)
    val recreated = StandardProjectionStatusObserver { posted += it }
    check(handoff.registerObserver(recreated) === stopping)
    check(!handoff.accepts(first, stopping) && handoff.accepts(recreated, stopping))
    for (late in listOf(starting, streaming, StandardProjectionStatus(StandardProjectionPhase.Recovering))) {
        handoff.update(id, late)
        check(handoff.currentStatus() === stopping && posted.last() === stopping)
    }
    val recoveryDrained = CountDownLatch(1)
    StandardSourceRecoveryDrain.submitHoldingLease(owner) { recoveryDrained.countDown() }
    check(recoveryDrained.await(2, TimeUnit.SECONDS))
    val contender = testOwner(HandoffPlatform())
    check(!StandardSourceRecoveryDrain.claim(contender)) {
        "process lease opened before projection resources drained"
    }
    StandardSourceRecoveryDrain.discard(contender)
    var releaseFails = true
    val resources = StandardProjectionResourceStack().also { stack ->
        check(stack.own { if (releaseFails) error("blocked physical resource") })
    }
    check(!resources.closeAndReport())
    check(handoff.hasCurrent() && handoff.currentStatus() === stopping && posted.none { it.isTerminal }) {
        "network drain was wrongly treated as projection release"
    }
    val blocked = testOwner(HandoffPlatform())
    check(!StandardSourceRecoveryDrain.claim(blocked)) {
        "combined lease opened while encoder/projection resource remained live"
    }
    StandardSourceRecoveryDrain.discard(blocked)
    releaseFails = false
    check(resources.closeAndReport())
    val stopped = StandardProjectionStatus(StandardProjectionPhase.Stopped)
    handoff.update(id, stopped)
    check(posted.single { it.isTerminal } === stopped && handoff.accepts(recreated, stopped))
    check(!handoff.hasCurrent() && handoff.currentStatus() == null)
    StandardSourceRecoveryDrain.releaseLease(owner)
    awaitReleased(contender)
    awaitReleased(blocked)
    val next = testOwner(HandoffPlatform())
    val nextId = handoff.publish(StandardProjectionRequest(0, inertIntent(), next))
    val nextStarting = posted.last()
    check(nextStarting == starting && nextStarting !== starting)
    check(!handoff.accepts(recreated, stopped) && !handoff.accepts(recreated, starting))
    handoff.update(id, stopped)
    check(handoff.accepts(recreated, nextStarting))
    check(handoff.consume(nextId, StandardProjectionStopOwner { error("already stopping") }) != null)
    // Notification or system revocation can initiate Stop without a UI click.
    handoff.update(nextId, StandardProjectionStatus(StandardProjectionPhase.Stopping))
    handoff.stopCurrent("duplicate UI stop")
    handoff.update(nextId, streaming)
    check(handoff.currentStatus()?.phase == StandardProjectionPhase.Stopping)
    val failed = StandardProjectionStatus(StandardProjectionPhase.Failed, "encoder failed")
    handoff.update(nextId, failed)
    check(posted.last() === failed && handoff.accepts(recreated, failed))
    handoff.unregisterObserver(recreated)
    check(!handoff.accepts(recreated, failed))
    StandardSourceRecoveryDrain.submit(next)
    awaitReleased(next)
}

private fun permissionDenialReturnsReadyOwnerForRetry() {
    val owner = testOwner(HandoffPlatform())
    check(StandardSourceRecoveryDrain.claim(owner))
    val first = StandardProjectionPermissionHandoff.publish(owner, permissionTarget)
    val consumed = StandardProjectionPermissionHandoff.consumeResult(first.id)
    check(consumed.first && consumed.second === owner)
    check(StandardSourceRecoveryDrain.isCurrent(owner)) {
        "a cancelled MediaProjection result drained the still-Ready source owner"
    }
    val retry = StandardProjectionPermissionHandoff.publish(owner, permissionTarget)
    check(retry.id != first.id) { "permission retry reused the one-use handoff identifier" }
    check(StandardProjectionPermissionHandoff.consumeResult(retry.id).second === owner)
    StandardSourceRecoveryDrain.submit(owner)
    awaitReleased(owner)
}

private fun blockedDisconnectWaitsForDrain(before: String) {
    val blockingPlatform = object : StandardSourceConnectionPlatform {
        private val path = StandardSourcePathObservation(1, "wifi", null, null)
        override fun start(observer: (StandardSourcePathObservation) -> Unit) = observer(path)
        override fun observation() = path
        override fun discoveryFingerprint() = "blocking"
        override fun makeTransport(defaultRoute: Boolean) = StandardSourceRouteTransport(
            StandardSourceDialRouteKind.Preferred, 1, "wifi", HandoffTransport(),
        )
        override fun close() = Unit
    }
    val blockingSession = BlockingCloseSession()
    val blockingOwner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.2", 9), blockingPlatform, { blockingSession },
    ).also(StandardSourceConnectionRecoveryOwner::start)
    val events = CopyOnWriteArrayList<StandardProjectionStatus>()
    val terminal = CountDownLatch(1)
    val observer = StandardProjectionStatusObserver { event ->
        events += event
        if (event.isTerminal) terminal.countDown()
    }
    val handoff = StandardProjectionHandoff
    check(handoff.registerObserver(observer) == null)
    check(StandardSourceRecoveryDrain.claim(blockingOwner))
    val pending = if (before == "pending") handoff.publish(
        StandardProjectionRequest(0, inertIntent(), blockingOwner)) else null
    val permission = if (before == "permission") StandardProjectionPermissionHandoff.publish(
        blockingOwner, permissionTarget) else null
    check(blockingSession.started.await(2, TimeUnit.SECONDS))
    val returnStarted = System.nanoTime()
    when {
        pending != null -> handoff.cancel(pending, "nonblocking UI teardown")
        permission != null -> {
            val cancelled = checkNotNull(StandardProjectionPermissionHandoff.cancel(permission.id))
            handoff.stopBeforeService(cancelled)
            val ignored = StandardProjectionPermissionHandoff.consumeResult(permission.id)
            check(ignored.first && ignored.second == null)
        }
        else -> handoff.stopBeforeService(blockingOwner)
    }
    check(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - returnStarted) < 100) {
        "handoff cancel blocked the UI owner"
    }
    check(StandardSourceRecoveryDrain.retainedForTesting(blockingOwner))
    val closeBlocked = blockingSession.closeEntered.await(2, TimeUnit.SECONDS)
    check(closeBlocked && handoff.currentStatus()?.phase == StandardProjectionPhase.Stopping)
    check(events.none { it.isTerminal })
    check(handoff.registerObserver(observer) === events.last())
    val blockedReconnect = testOwner(HandoffPlatform())
    val contenderClaimed = StandardSourceRecoveryDrain.claim(blockedReconnect)
    if (closeBlocked) check(!contenderClaimed) {
        "new RecoveryOwner overlapped a blocked pre-FGS drain" }
    StandardSourceRecoveryDrain.discard(blockedReconnect)
    blockingSession.releaseClose.countDown()
    awaitReleased(blockingOwner)
    awaitReleased(blockedReconnect)
    check(terminal.await(2, TimeUnit.SECONDS))
    check(events.single { it.isTerminal }.phase == StandardProjectionPhase.Stopped)
    check(handoff.accepts(observer, events.last()) && handoff.currentStatus() == null)
    handoff.unregisterObserver(observer)
}

fun main() {
    val initialConfiguration = StandardSourceVideoConfiguration(1920, 1080, 30)
    val configurationOwner = StandardProjectionConfigurationOwner()
    check(!configurationOwner.onConfigurationChanged())
    configurationOwner.begin(1uL, initialConfiguration)
    check(configurationOwner.onConfigurationChanged())
    val portrait = checkNotNull(standardSourceCaptureConfiguration(1440, 2560))
    check(portrait == StandardSourceVideoConfiguration(1080, 1920, 30))
    check(standardSourceCaptureConfiguration(0, 2560) == null)
    check(standardSourceCaptureConfiguration(1921, 1081)?.let {
        it.width <= 1920 && it.height % 2 == 0 && it.width % 2 == 0 } == true)
    check(!configurationOwner.observe(2uL, portrait)) { "stale callback resized current session" }
    check(configurationOwner.observe(1uL, portrait))
    check(!configurationOwner.observe(1uL, portrait)) { "duplicate resize scheduled a second encoder" }
    check(configurationOwner.observe(1uL, initialConfiguration)) {
        "reverse rotation lost while the previous resize was still in flight"
    }
    configurationOwner.clear()
    check(!configurationOwner.observe(1uL, portrait)) { "resize accepted after drain" }
    check(!configurationOwner.onConfigurationChanged())

    check(standardSourceEndpointFromInput(" receiver.local ", 7474)?.host == "receiver.local")
    check(standardSourceEndpointFromInput("[2001:db8::1]", 7474) != null)
    check(standardSourceEndpointFromInput("a b", 7474) == null)
    check(standardSourceEndpointFromInput("[2001:db8::1", 7474) == null)
    check(standardSourceEndpointFromInput("x".repeat(254), 7474) == null)

    val permissionOwner = testOwner(HandoffPlatform())
    check(StandardSourceRecoveryDrain.claim(permissionOwner))
    val permission = StandardProjectionPermissionHandoff.publish(permissionOwner, permissionTarget)
    check(StandardProjectionPermissionHandoff.current()?.recoveryOwner === permissionOwner)
    check(StandardProjectionPermissionHandoff.hasCurrent())
    val recreated = StandardProjectionPermissionHandoff.current()
    check(recreated?.id == permission.id)
    val consumed = StandardProjectionPermissionHandoff.consumeResult(recreated.id)
    check(consumed.first && consumed.second === permissionOwner)
    check(!StandardProjectionPermissionHandoff.hasCurrent())
    check(StandardSourceRecoveryDrain.isCurrent(permissionOwner)) {
        "Activity recreation drained the pending permission owner"
    }
    StandardSourceRecoveryDrain.submit(permissionOwner)
    awaitReleased(permissionOwner)

    val cancelledOwner = testOwner(HandoffPlatform())
    check(StandardSourceRecoveryDrain.claim(cancelledOwner))
    val cancelled = StandardProjectionPermissionHandoff.publish(cancelledOwner, permissionTarget)
    check(StandardProjectionPermissionHandoff.cancel(cancelled.id) === cancelledOwner)
    StandardSourceRecoveryDrain.submit(cancelledOwner)
    val replacement = testOwner(HandoffPlatform())
    check(runCatching {
        StandardProjectionPermissionHandoff.publish(replacement, permissionTarget)
    }.isFailure) {
        "cancelled consent result could be spliced into a replacement owner"
    }
    StandardSourceRecoveryDrain.discard(replacement)
    val cancelledResultId = checkNotNull(StandardProjectionPermissionHandoff.currentId())
    check(cancelledResultId == cancelled.id && StandardProjectionPermissionHandoff.current() == null)
    val discarded = StandardProjectionPermissionHandoff.consumeResult(cancelledResultId)
    check(discarded.first && discarded.second == null)
    awaitReleased(cancelledOwner); awaitReleased(replacement)
    val freshOwner = testOwner(HandoffPlatform())
    check(StandardSourceRecoveryDrain.claim(freshOwner))
    val fresh = StandardProjectionPermissionHandoff.publish(freshOwner, permissionTarget)
    check(!StandardProjectionPermissionHandoff.consumeResult(cancelled.id).first)
    check(StandardProjectionPermissionHandoff.current()?.id == fresh.id) {
        "late cancelled result consumed the fresh permission owner"
    }
    check(StandardProjectionPermissionHandoff.cancel(fresh.id) === freshOwner)
    check(StandardProjectionPermissionHandoff.consumeResult(fresh.id).first)
    StandardSourceRecoveryDrain.submit(freshOwner)
    awaitReleased(freshOwner)

    for (before in listOf("pending", "permission", "activity")) blockedDisconnectWaitsForDrain(before)
    combinedLeaseCoversProjectionResourceDrain()
    permissionDenialReturnsReadyOwnerForRetry()

    val occupiedOwner = testOwner(HandoffPlatform())
    val occupiedId = StandardProjectionHandoff.publish(
        StandardProjectionRequest(0, inertIntent(), occupiedOwner))
    val rolledBack = testOwner(HandoffPlatform())
    StandardSourceRecoveryDrain.releaseLease(occupiedOwner) // simulate the historic release/terminal gap
    check(StandardSourceRecoveryDrain.claim(rolledBack))
    check(StandardProjectionHandoff.publishOrClose(
        StandardProjectionRequest(0, inertIntent(), rolledBack)) == null)
    StandardProjectionHandoff.cancel(occupiedId, "rollback fixture")
    awaitReleased(occupiedOwner); awaitReleased(rolledBack)
    check(!StandardSourceRecoveryDrain.isCurrent(rolledBack)) {
        "handoff conflict leaked a newly claimed process owner"
    }
    val afterRollback = testOwner(HandoffPlatform())
    val afterRollbackId = StandardProjectionHandoff.publish(
        StandardProjectionRequest(0, inertIntent(), afterRollback))
    StandardProjectionHandoff.cancel(afterRollbackId, "rollback reopened")
    awaitReleased(afterRollback)

    val platform = HandoffPlatform()
    val owner = testOwner(platform)
    val observer = StandardProjectionStatusObserver { throw IllegalStateException("synthetic UI failure") }
    StandardProjectionHandoff.registerObserver(observer)
    StandardProjectionHandoff.publish(StandardProjectionRequest(0, inertIntent(), owner))
    StandardProjectionHandoff.stopCurrent("pending stop")
    awaitClosed(platform)
    awaitReleased(owner)
    check(!StandardProjectionHandoff.hasCurrent())
    StandardProjectionHandoff.unregisterObserver(observer)

    val firstPlatform = HandoffPlatform()
    val firstOwner = testOwner(firstPlatform)
    StandardProjectionHandoff.publish(StandardProjectionRequest(0, inertIntent(), firstOwner))
    val secondPlatform = HandoffPlatform()
    val publishConflict = StandardProjectionHandoff.publishOrClose(
        StandardProjectionRequest(0, inertIntent(), testOwner(secondPlatform)),
    )
    check(publishConflict == null)
    awaitClosed(secondPlatform)
    StandardProjectionHandoff.stopCurrent("conflict cleanup")
    awaitClosed(firstPlatform)
    awaitReleased(firstOwner)

    repeat(25) {
        val racedPlatform = HandoffPlatform()
        val id = StandardProjectionHandoff.publish(
            StandardProjectionRequest(0, inertIntent(), testOwner(racedPlatform)))
        val ready = CountDownLatch(1)
        val go = CountDownLatch(1)
        val consumer = Thread {
            ready.countDown(); go.await()
            StandardProjectionHandoff.consume(id, StandardProjectionStopOwner {})
        }
        consumer.start()
        check(ready.await(2, TimeUnit.SECONDS))
        go.countDown()
        StandardProjectionHandoff.stopCurrent("raced stop")
        consumer.join()
        StandardProjectionHandoff.stopCurrent("raced active stop")
        if (StandardProjectionHandoff.hasCurrent()) StandardProjectionHandoff.update(
            id, StandardProjectionStatus(StandardProjectionPhase.Stopped, "test cleanup"))
        check(!StandardProjectionHandoff.hasCurrent()) { "consume/stopCurrent left zombie owner" }
        val current = StandardSourceRecoveryDrain.currentForTesting()
        if (current != null) {
            StandardSourceRecoveryDrain.submit(current)
            awaitReleased(current)
        }
    }
    println("ok: stopping waits for Activity, consent, handoff or FGS drain and fences delayed observers")
    println("ok: MediaProjection consent survives Activity recreation without owner splice")
    println("ok: invalid source targets fail before replacing a live connection")
    println("ok: handoff observer failure cannot strand a pending RecoveryOwner")
    println("ok: conflicting handoff closes the unaccepted RecoveryOwner exactly once")
    println("ok: stopCurrent is atomic against pending consume and leaves no zombie owner")
}
