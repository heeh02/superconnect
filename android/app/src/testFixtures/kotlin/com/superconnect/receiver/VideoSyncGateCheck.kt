package com.superconnect.receiver

import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.withLock

fun runVideoSyncGateChecks() {
    val gate = VideoSyncGate()

    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Drop) {
        "a keyframe received before the decoder exists must not be consumed"
    }

    gate.onDecoderStarted()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "a fresh decoder must wait for a keyframe"
    }
    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Start) {
        "the first keyframe after decoder start must anchor playback"
    }
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Submit) {
        "P-frames must flow after the decoder is anchored"
    }

    gate.onDecoderStopped()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "frames must not be submitted while the surface decoder is gone"
    }
    gate.onDecoderStarted()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "a recreated decoder must not consume stale P-frames"
    }
    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Start) {
        "a recreated decoder must be re-anchored by a new keyframe"
    }

    check(AndroidVideoCompatibility.advertisedCodecs() == listOf("h264")) {
        "generic Android must advertise the broadly decodable baseline codec"
    }
    check(AndroidVideoCompatibility.advertisedRefreshRate(120f) == 60f) {
        "Android receiver frame rate must not exceed its 60fps decoder timeline"
    }
    check(AndroidVideoCompatibility.suggestedMaxInputSize(1920, 1080) >= 3_000_000) {
        "1080p decoder input budget must fit a large inline-SPS/PPS IDR"
    }
    check(AndroidVideoCompatibility.suggestedMaxInputSize(100_000, 100_000) <= 16 * 1024 * 1024) {
        "decoder input budget must stay bounded for malformed dimensions"
    }
    check(AndroidVideoCompatibility.suggestedMaxInputSize(Int.MAX_VALUE, Int.MAX_VALUE) ==
        16 * 1024 * 1024) { "dimension product overflowed before applying the input budget" }
    runVideoFrameOwnershipQueueChecks()
    blockedDecoderRetainsNativeOwnership()
    delayedDecoderConfigurationCannotHoldUiOrInstallAfterReset()
    videoConfigIsBoundToTheSessionAndPublication()
    decoderResultCannotTargetAnotherPeer()
    boundedDecoderBytesAreReleased()
    println("Android video sync: all lifecycle/compatibility checks passed")
}

private fun runVideoFrameOwnershipQueueChecks() {
    val queue = VideoFrameOwnershipQueue()
    val first = ByteArray(32) { 1 }
    val replacementKeyframe = ByteArray(32) { 2 }
    check(queue.offer(first, false, 1, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(replacementKeyframe, true, 2, 2) == VideoFrameAdmission.Accepted)
    check(first.all { it == 0.toByte() } && replacementKeyframe.any { it != 0.toByte() }) {
        "keyframe replacement did not release only the superseded decoder owner"
    }
    val normal = checkNotNull(queue.take())
    check(normal.data === replacementKeyframe)
    normal.release()
    check(replacementKeyframe.all { it == 0.toByte() }) {
        "normal MediaCodec submission did not release its accepted owner"
    }

    val queuedOne = ByteArray(32) { 3 }
    val queuedTwo = ByteArray(32) { 4 }
    val rejected = ByteArray(32) { 5 }
    check(queue.offer(queuedOne, false, 3, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(queuedTwo, false, 4, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(rejected, false, 5, 2) == VideoFrameAdmission.Backpressured)
    check(queuedOne.all { it == 0.toByte() } && queuedTwo.all { it == 0.toByte() } &&
        rejected.any { it != 0.toByte() } && queue.isAwaitingKeyframe) {
        "backpressure did not release queued owners while preserving caller ownership of rejection"
    }
    rejected.fill(0)

    val staleDelta = ByteArray(32) { 6 }
    check(queue.offer(staleDelta, false, 6, 2) == VideoFrameAdmission.Rejected &&
        staleDelta.any { it != 0.toByte() }) {
        "resync rejection consumed a payload that still belongs to the caller"
    }
    staleDelta.fill(0)

    val stopOwned = ByteArray(32) { 7 }
    check(queue.offer(stopOwned, true, 7, 2) == VideoFrameAdmission.Accepted &&
        !queue.isAwaitingKeyframe)
    queue.releaseAll()
    check(stopOwned.all { it == 0.toByte() } && queue.isEmpty) {
        "decoder stop/error cleanup retained an accepted payload"
    }
}

private fun blockedDecoderRetainsNativeOwnership() {
    val enteringCodec = CountDownLatch(1)
    val unblock = CountDownLatch(1)
    val released = AtomicInteger()
    val decodeThread = AtomicReference<Thread>()
    val releaseThread = AtomicReference<Thread>()
    val worker = DecoderWorker(
        decode = {
            decodeThread.set(Thread.currentThread())
            enteringCodec.countDown()
            // Model a vendor dequeue that ignores cancellation until its native call returns.
            while (unblock.count > 0) {
                try { unblock.await() } catch (_: InterruptedException) {}
            }
        },
        release = {
            releaseThread.set(Thread.currentThread())
            released.incrementAndGet()
        },
    )
    worker.start()
    try {
        check(enteringCodec.await(2, TimeUnit.SECONDS))
        check(!worker.stop(10)) { "blocked native call reported drained" }
        check(!worker.stop(0))
        check(runCatching { worker.start() }.isFailure)
        check(released.get() == 0) { "timed-out stop released a codec still in use" }
    } finally { unblock.countDown() }
    check(worker.stop(2_000) && worker.stop(0))
    check(released.get() == 1 && releaseThread.get() === decodeThread.get()) {
        "native release must occur once on the codec worker"
    }
}

private fun boundedDecoderBytesAreReleased() {
    val queue = VideoFrameOwnershipQueue(byteLimit = 10)
    val first = ByteArray(6) { 1 }
    val excess = ByteArray(5) { 2 }
    check(queue.offer(first, true, 1, 4) == VideoFrameAdmission.Accepted)
    check(queue.offer(excess, false, 2, 4) == VideoFrameAdmission.Backpressured)
    check(first.all { it == 0.toByte() } && excess.all { it == 2.toByte() })
    check(queue.isAwaitingKeyframe && queue.isEmpty)
    check(queue.offer(excess, false, 3, 4) == VideoFrameAdmission.Rejected)
    check(queue.offer(excess, true, 4, 4) == VideoFrameAdmission.Accepted)
    checkNotNull(queue.take()).release()
    val complete = ByteArray(10) { 3 }
    check(queue.offer(complete, false, 5, 4) == VideoFrameAdmission.Accepted)
    queue.releaseAll()
    check(complete.all { it == 0.toByte() })
}

private fun delayedDecoderConfigurationCannotHoldUiOrInstallAfterReset() {
    for (throwOnReturn in listOf(false, true)) {
        val gate = ReceiverDecoderInstallation()
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val discarded = AtomicInteger()
        val result = AtomicReference<DecoderStart>()
        val background = Thread {
            result.set(gate.lock.withLock {
                gate.configure(
                    current = { true },
                    start = {
                        started.countDown()
                        check(release.await(4, TimeUnit.SECONDS))
                        if (throwOnReturn) error("stale startup failure")
                    },
                    discard = { discarded.incrementAndGet() },
                    failed = { error("old decoder failure reached a new surface") },
                    install = { error("retired decoder was installed") },
                )
            })
        }
        background.start()
        try {
            check(started.await(2, TimeUnit.SECONDS))
            check(gate.lock.tryLock(1, TimeUnit.SECONDS)) { "vendor configure retained the UI lock" }
            // Model destruction and recreation with the very same Surface wrapper and generation.
            try { gate.invalidate() } finally { gate.lock.unlock() }
        } finally { release.countDown() }
        background.join(2_000)
        check(!background.isAlive && result.get() == DecoderStart.Deferred && discarded.get() == 1)

        var installed = false
        fun install() = gate.lock.withLock {
            gate.configure(
                current = { true }, start = {}, discard = { error("unexpected discard") },
                failed = { throw it }, install = { installed = true; true },
            )
        }
        check(install() == DecoderStart.Started && installed)
        gate.close()
        installed = false
        check(install() == DecoderStart.Deferred && !installed)
    }
}

private fun videoConfigIsBoundToTheSessionAndPublication() {
    val config = ReceiverVideoConfiguration<Any>()
    val previous = Any()
    val replacement = Any()
    check(config.current(previous) == null)
    val stale = config.replace(previous, 1280, 720, "h264", false)
    check(config.current(previous) === stale) // Deferred until a Surface appears.
    val fresh = config.replace(previous, 1280, 720, "h264", false)
    check(config.current(previous) !== stale && config.current(previous) === fresh)
    check(config.current(replacement) == null) { "new peer inherited the previous video_config" }
    config.clear()
    check(config.current(previous) == null && config.current(null) == null)
    val live = config.replace(replacement, 720, 1280, "h264", true)
    check(config.current(previous) == null && config.current(replacement) === live)
}

private fun decoderResultCannotTargetAnotherPeer() {
    val pending = ArrayList<() -> Unit>()
    val requests = ArrayList<Long>()
    val facts = ArrayList<ReceiverPresentationFact>()
    var peer = 5L
    fun owner(id: Long, generation: Long) = ReceiverDecoderEvents(
        id, generation, { peer == id }, { pending.add(it) }, { requests.add(it) }, { facts.add(it) },
    )
    val old = owner(peer, 200)
    old.completed(DecoderStart.Started)
    check(pending.size == 1 && requests.isEmpty()) { "keyframe request synchronously nested Session.lock" }
    peer = 6L
    val replacement = owner(peer, 201)
    pending.removeAt(0).invoke()
    old.completed(DecoderStart.Failed)
    old.completed(DecoderStart.Started, recovering = true)
    old.presented()
    check(requests.isEmpty() && facts.isEmpty())
    replacement.configured(1280, 720)
    replacement.completed(DecoderStart.Started)
    pending.forEach { it() }
    pending.clear()
    check(requests == listOf(201L))
    check(facts.single().generation == peer)
    replacement.requestKeyframe()
    replacement.close()
    pending.forEach { it() }
    replacement.completed(DecoderStart.Failed)
    check(requests == listOf(201L) && facts.size == 1)
}
