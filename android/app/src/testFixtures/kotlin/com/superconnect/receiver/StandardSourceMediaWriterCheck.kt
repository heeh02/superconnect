package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameCodec
import com.superconnect.protocol.FrameDecoder
import com.superconnect.protocol.FrameFlags
import com.superconnect.protocol.Frame
import com.superconnect.protocol.VideoFrameMeta
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference

private fun plainFrame(channel: Int, flags: Int, payload: ByteArray): ByteArray =
    FrameCodec.encode(channel, flags, payload)

private fun aLedgerReadCannotExcludeResumedVideoOrPublishAfterClose() {
    val configured = CountDownLatch(1)
    val sampling = CountDownLatch(1)
    val release = CountDownLatch(1)
    val written = CountDownLatch(1)
    val observed = AtomicReference<Result<StandardSourceMediaLedgerSnapshot?>>()
    val owner = StandardSourceSessionMediaOwner(
        send = { true }, keyframe = {}, fatal = { reason, _ -> error(reason) },
        submitted = written::countDown, frame = ::plainFrame,
        beforeSnapshot = {
            sampling.countDown()
            check(release.await(5, TimeUnit.SECONDS))
        },
    )
    check(owner.begin(188, StandardSourceVideoConfiguration(640, 480, 30), configured::countDown))
    check(configured.await(2, TimeUnit.SECONDS))
    val sampler = Thread({ observed.set(runCatching { owner.snapshot() }) }, "media-ledger-read")
    sampler.start()
    try {
        check(sampling.await(2, TimeUnit.SECONDS))
        val resumed = StandardEncodedAccessUnit(byteArrayOf(0, 0, 1, 0x65), true, 1_000, 188)
        check(deliverStandardEncodedAccessUnit(resumed, owner::offer)) {
            "observer excluded the first resumed frame from writer admission"
        }
        check(written.await(2, TimeUnit.SECONDS) && resumed.isReleased)
        owner.close()
    } finally {
        release.countDown()
        sampler.join(2_000)
        owner.close()
    }
    check(!sampler.isAlive && observed.get().getOrThrow() == null) {
        "a delayed media sample published after writer retirement"
    }
}

private fun retryableWriterFinalization() {
    val closeAttempts = AtomicInteger(0)
    val frees = AtomicInteger(0)
    val writer = StandardSourceMediaWriter(
        streamEpoch = 94,
        send = { true },
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { _, _ -> },
        ledgerCloser = { ledger ->
            if (closeAttempts.incrementAndGet() == 1) error("injected ledger close failure")
            ledger.close()
            frees.incrementAndGet()
        },
    )

    check(!writer.closeAndDrain(2_000)) { "failed ledger finalization reported drained" }
    check(frees.get() == 0) { "failed finalization released the ledger" }
    check(writer.closeAndDrain(2_000)) { "retained ledger did not finalize on retry" }
    check(frees.get() == 1) { "ledger was not freed exactly once after retry" }
    check(writer.closeAndDrain(2_000)) { "finalized writer close was not idempotent" }
    check(frees.get() == 1) { "finalized writer freed the ledger more than once" }
}

private fun retryableSessionMediaOwnerClose() {
    val closeAttempts = AtomicInteger(0)
    val frees = AtomicInteger(0)
    val owner = StandardSourceSessionMediaOwner(
        send = { true },
        keyframe = {},
        fatal = { _, _ -> },
        submitted = {},
        frame = ::plainFrame,
        writerFactory = { streamEpoch ->
            StandardSourceMediaWriter(
                streamEpoch = streamEpoch,
                send = { true },
                frame = ::plainFrame,
                requestKeyframe = {},
                fatal = { _, _ -> },
                ledgerCloser = { ledger ->
                    if (closeAttempts.incrementAndGet() == 1) {
                        error("injected owner ledger close failure")
                    }
                    ledger.close()
                    frees.incrementAndGet()
                },
            )
        },
    )
    check(owner.begin(95, StandardSourceVideoConfiguration(640, 480, 30)) {})
    check(runCatching { owner.close() }.isFailure) {
        "owner hid the first writer finalization failure"
    }
    check(frees.get() == 0)
    owner.close()
    check(frees.get() == 1) { "owner did not retain and retry its exact writer" }
    owner.close()
    check(frees.get() == 1) { "closed owner released its writer more than once" }
}

private fun throwingStartCleansUpInReverseOrder() {
    val events = Collections.synchronizedList(mutableListOf<String>())
    val owner = StandardSourceSessionMediaOwner(
        send = { true },
        keyframe = {},
        fatal = { _, _ -> },
        submitted = {},
        frame = ::plainFrame,
        writerFactory = { streamEpoch ->
            StandardSourceMediaWriter(
                streamEpoch = streamEpoch,
                send = { true },
                frame = ::plainFrame,
                requestKeyframe = {},
                fatal = { _, _ -> },
                beforeStart = {
                    events += "start"
                    error("injected start failure")
                },
                ledgerCloser = { ledger ->
                    events += "close"
                    ledger.close()
                },
            )
        },
    )

    check(!owner.begin(96, StandardSourceVideoConfiguration(640, 480, 30)) {})
    check(events.toList() == listOf("start", "close")) {
        "throwing writer start was not cleaned up in reverse ownership order: $events"
    }
    owner.close()
    check(events.toList() == listOf("start", "close")) {
        "successfully cleaned failed-start writer was retained by the owner"
    }

    val retryEvents = Collections.synchronizedList(mutableListOf<String>())
    val closeAttempts = AtomicInteger(0)
    val retryingOwner = StandardSourceSessionMediaOwner(
        send = { true },
        keyframe = {},
        fatal = { _, _ -> },
        submitted = {},
        frame = ::plainFrame,
        writerFactory = { streamEpoch ->
            StandardSourceMediaWriter(
                streamEpoch = streamEpoch,
                send = { true },
                frame = ::plainFrame,
                requestKeyframe = {},
                fatal = { _, _ -> },
                beforeStart = {
                    retryEvents += "start"
                    error("injected start failure with failed cleanup")
                },
                ledgerCloser = { ledger ->
                    retryEvents += "close"
                    if (closeAttempts.incrementAndGet() == 1) {
                        error("injected failed-start cleanup failure")
                    }
                    ledger.close()
                },
            )
        },
    )
    check(!retryingOwner.begin(97, StandardSourceVideoConfiguration(640, 480, 30)) {})
    check(retryEvents.toList() == listOf("start", "close"))
    retryingOwner.close()
    check(retryEvents.toList() == listOf("start", "close", "close")) {
        "failed reverse cleanup did not retain the exact created writer for retry"
    }
}

/** The recovery CONTROL and its IDR must share one ordered physical write. */
private fun recoveryAnchorAndIdrUseOneOrderedWrite() {
    val effects = mutableListOf<StandardSourceMediaRecoveryEffect>()
    val recovery = StandardSourceMediaRecoveryRuntime(98, effects::add)
    val writes = Collections.synchronizedList(mutableListOf<ByteArray>())
    val anchorObserved = CountDownLatch(1)
    val anchorReturned = CountDownLatch(1)
    val allowAnchorReturn = CountDownLatch(1)
    val competingDone = CountDownLatch(1)
    val splitAnchor = AtomicInteger(0)
    val offerDone = CountDownLatch(1)
    val offered = AtomicReference<Boolean>()

    fun decode(bytes: ByteArray): List<Frame> {
        val decoder = FrameDecoder()
        return try { decoder.push(bytes) } finally { decoder.close() }
    }
    fun isRecoveryAnchor(bytes: ByteArray): Boolean {
        val frames = decode(bytes)
        return frames.size == 1 && frames.single().channel == Channel.CONTROL.value &&
            MediaRecoveryNative.decode(frames.single().payload, MediaRecoveryWireType.Anchor) != null
    }
    val send: (ByteArray) -> Boolean = { bytes ->
        val copy = bytes.copyOf()
        writes += copy
        val frames = decode(bytes)
        val anchor = frames.firstOrNull()?.let {
            it.channel == Channel.CONTROL.value &&
                MediaRecoveryNative.decode(it.payload, MediaRecoveryWireType.Anchor) != null
        } == true
        val hasVideo = frames.any { it.channel == Channel.VIDEO.value }
        if (anchor && !hasVideo && isRecoveryAnchor(bytes)) {
            splitAnchor.set(1)
            anchorObserved.countDown()
            check(allowAnchorReturn.await(2, TimeUnit.SECONDS)) { "anchor write was not released" }
        } else if (anchor && hasVideo) {
            anchorObserved.countDown()
        }
        if (anchorObserved.count == 0L && (anchor && !hasVideo || hasVideo)) {
            anchorReturned.countDown()
        }
        true
    }
    recovery.lossDetected()
    val writer = StandardSourceMediaWriter(
        streamEpoch = 98,
        send = send,
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { reason, _ -> error("unexpected recovery writer fatal: $reason") },
        recoveryAnchor = { sourceFrameId ->
            recovery.pendingAnchor(sourceFrameId) { identity ->
                val payload = checkNotNull(MediaRecoveryNative.encode(MediaRecoveryWireType.Anchor, identity))
                StandardSourcePreparedRecovery(identity, payload)
            }
        },
        recoverySubmitted = recovery::localSubmitted,
    )
    try {
        check(writer.start(StandardSourceVideoConfiguration(640, 480, 30)) {})
        val unit = StandardEncodedAccessUnit(
            byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 1_000,
        )
        Thread({ offered.set(writer.offer(unit)); offerDone.countDown() }, "recovery-writer-offer").start()
        check(anchorObserved.await(2, TimeUnit.SECONDS)) { "recovery anchor was not physically written" }
        if (splitAnchor.get() == 1) {
            Thread({
                send(plainFrame(Channel.CONTROL.value, 0, byteArrayOf(0x55)))
                competingDone.countDown()
            }, "competing-control-write").start()
            check(competingDone.await(2, TimeUnit.SECONDS)) { "competing control did not write" }
            allowAnchorReturn.countDown()
        } else {
            check(anchorReturned.await(2, TimeUnit.SECONDS)) { "combined recovery write did not return" }
            Thread({
                send(plainFrame(Channel.CONTROL.value, 0, byteArrayOf(0x55)))
                competingDone.countDown()
            }, "competing-control-write").start()
            check(competingDone.await(2, TimeUnit.SECONDS)) { "competing control did not write" }
        }
        check(offerDone.await(2, TimeUnit.SECONDS) && offered.get() == true)
        check(writes.size == 3) { "expected config, one recovery transaction, and competing control: $writes" }
        check(splitAnchor.get() == 0) {
            "recovery anchor and IDR were exposed as separate ordered writes: $writes"
        }
        check(recovery.snapshot().state ==
            StandardSourceMediaRecoveryRuntime.STATE_AWAITING_RECEIVER_ACCEPTANCE) {
            "local completion was not observed"
        }
        check(recovery.receiverOutput(MediaRecoveryIdentity(98, 1, 1)).let { recovery.snapshot().state } ==
            StandardSourceMediaRecoveryRuntime.STATE_ACTIVE)
        println("ok: recovery anchor and IDR share one ordered write and report local completion")
    } finally {
        allowAnchorReturn.countDown()
        writer.close()
        recovery.close()
    }
}

/** Production writer barrier for a rotated capture: one session/epoch, two video_config frames. */
private fun sameSessionGeometryConfigBarrier() {
    val writes = Collections.synchronizedList(mutableListOf<ByteArray>())
    val configurations = Collections.synchronizedList(mutableListOf<CanonicalVideoConfig>())
    val initialSent = CountDownLatch(1)
    val replacementSent = CountDownLatch(1)
    val replacementResult = AtomicReference<Boolean>()
    val writer = StandardSourceMediaWriter(
        streamEpoch = 120,
        send = { bytes ->
            val copy = bytes.copyOf()
            writes += copy
            val frame = FrameDecoder().let { decoder ->
                try { decoder.push(bytes).singleOrNull() } finally { decoder.close() }
            }
            if (frame?.channel == Channel.CONTROL.value) {
                VideoConfigWireNative.decode(frame.payload)?.let {
                    configurations += it
                    if (configurations.size == 1) initialSent.countDown()
                    if (configurations.size == 2) replacementSent.countDown()
                }
            }
            true
        },
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { reason, _ -> error("unexpected geometry writer fatal: $reason") },
    )
    try {
        check(writer.start(StandardSourceVideoConfiguration(1920, 1080, 30)) {})
        check(initialSent.await(2, TimeUnit.SECONDS)) { "initial video_config was not sent" }
        val oldFrame = StandardEncodedAccessUnit(
            byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 1_000,
        )
        check(deliverStandardEncodedAccessUnit(oldFrame, writer::offer))
        val next = StandardSourceVideoConfiguration(864, 1920, 30)
        check(writer.reconfigure(next) { replacementResult.set(it) })
        val blocked = StandardEncodedAccessUnit(
            byteArrayOf(0, 0, 0, 1, 0x65, 1), true, presentationTimeUs = 2_000,
        )
        check(!deliverStandardEncodedAccessUnit(blocked, writer::offer) && blocked.isReleased) {
            "old encoder output crossed the same-session video_config barrier"
        }
        check(replacementSent.await(2, TimeUnit.SECONDS)) { "replacement video_config was not sent" }
        check(replacementResult.get() == true)
        val held = StandardEncodedAccessUnit(
            byteArrayOf(0, 0, 0, 1, 0x65, 2), true, presentationTimeUs = 3_000,
        )
        check(!deliverStandardEncodedAccessUnit(held, writer::offer) && held.isReleased) {
            "writer admitted video before the replacement encoder resumed"
        }
        check(writer.resumeAfterReconfigure())
        val fresh = StandardEncodedAccessUnit(
            byteArrayOf(0, 0, 0, 1, 0x65, 3), true, presentationTimeUs = 4_000,
        )
        check(deliverStandardEncodedAccessUnit(fresh, writer::offer))
        val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
        while (writes.size < 4 && System.nanoTime() < deadline) Thread.yield()
        check(writes.size == 4) { "same-session geometry did not preserve ordered media writes: $writes" }
        check(configurations.map { it.width to it.height } == listOf(1920 to 1080, 864 to 1920))
        val videoFrames = writes.drop(1).filter { bytes ->
            FrameDecoder().let { decoder ->
                try { decoder.push(bytes).singleOrNull()?.channel == Channel.VIDEO.value }
                finally { decoder.close() }
            }
        }
        check(videoFrames.size == 2)
        videoFrames.forEachIndexed { index, bytes ->
            val frame = FrameDecoder().let { decoder ->
                try { decoder.push(bytes).single() } finally { decoder.close() }
            }
            val meta = checkNotNull(VideoFrameMeta.parse(frame.payload))
            check(meta.fields.streamEpoch == 120L)
            check(meta.fields.sourceFrameId == index + 1L)
        }
        val landscape = checkNotNull(standardSourceCaptureConfiguration(2400, 1080))
        val portrait = checkNotNull(standardSourceCaptureConfiguration(1080, 2400))
        check((landscape.width to landscape.height) == (1920 to 864))
        check((portrait.width to portrait.height) == (864 to 1920))
        println("ok: captured geometry reconfigures video_config in one stream epoch without crossing old AUs")
    } finally {
        writer.close()
    }
}

fun main() {
    aLedgerReadCannotExcludeResumedVideoOrPublishAfterClose()
    threadStartFailureKeepsTheExactLedgerOwned()
    val writes = Collections.synchronizedList(mutableListOf<ByteArray>())
    val borrowedWrites = Collections.synchronizedList(mutableListOf<ByteArray>())
    val submitted = CountDownLatch(3)
    val fatal = CountDownLatch(1)
    val writer = StandardSourceMediaWriter(
        streamEpoch = 91,
        queueCapacity = 2,
        send = {
            borrowedWrites += it
            writes += it.copyOf()
            submitted.countDown()
            true
        },
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { _, _ -> fatal.countDown() },
    )
    val configured = CountDownLatch(1)
    check(writer.start(StandardSourceVideoConfiguration(1280, 720, 30), configured::countDown))
    check(configured.await(2, TimeUnit.SECONDS))
    val keyUnit = StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 7_000,
    )
    val deltaUnit = StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x41), false, presentationTimeUs = 6_000,
    )
    check(writer.offer(keyUnit) && keyUnit.isReleased &&
        keyUnit.bytes.all { it == 0.toByte() })
    check(writer.offer(deltaUnit) && deltaUnit.isReleased &&
        deltaUnit.bytes.all { it == 0.toByte() })
    check(submitted.await(2, TimeUnit.SECONDS))
    waitForWipe(borrowedWrites)

    val decoder = FrameDecoder()
    val configFrame = decoder.push(writes[0]).single()
    check(configFrame.channel == Channel.CONTROL.value)
    check(String(configFrame.payload).contains("\"type\":\"video_config\""))
    check(String(configFrame.payload).contains("\"lowLatency\":false"))
    val video = decoder.push(writes[1]).single()
    check(video.channel == Channel.VIDEO.value && video.flags == FrameFlags.KEYFRAME)
    val parsed = checkNotNull(VideoFrameMeta.parse(video.payload))
    check(parsed.fields.wireVersion == 2)
    check(parsed.fields.sourceFrameId == 1L && parsed.fields.accessUnitSeq == 1L)
    check(parsed.fields.streamEpoch == 91L && parsed.fields.isKeyframe)
    check(parsed.fields.captureTimeMs == 7L)
    check(parsed.payload.contentEquals(byteArrayOf(0, 0, 0, 1, 0x65)))
    val deltaVideo = decoder.push(writes[2]).single()
    val deltaParsed = checkNotNull(VideoFrameMeta.parse(deltaVideo.payload))
    check(deltaParsed.fields.captureTimeMs == 8L) {
        "non-monotonic encoder PTS did not advance captureTimeMs"
    }
    check(writer.snapshot().encoded == 2L)
    check(writer.snapshot().reliableSubmitted == 2L)
    check(writer.snapshot().pending == 0L)
    check(fatal.count == 1L)
    writer.close()
    decoder.close()

    var failedBorrowed: ByteArray? = null
    val failed = StandardSourceMediaWriter(
        streamEpoch = 92,
        queueCapacity = 1,
        send = { failedBorrowed = it; false },
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { _, _ -> fatal.countDown() },
    )
    check(failed.start(StandardSourceVideoConfiguration(640, 480, 30)) {})
    check(fatal.await(2, TimeUnit.SECONDS))
    failed.close()
    check(checkNotNull(failedBorrowed).all { it == 0.toByte() }) {
        "failed source write retained its owned frame"
    }
    val failedSnapshot = failed.snapshotAtCloseForTesting()
    check(failedSnapshot.encoded ==
        failedSnapshot.reliableSubmitted + failedSnapshot.dropped + failedSnapshot.pending)
    check(failedSnapshot.pending == 0L)

    val writeNumber = AtomicInteger(0)
    val blockedWrite = CountDownLatch(1)
    val releaseWrite = CountDownLatch(1)
    var blockedBorrowed: ByteArray? = null
    val blockingWriter = StandardSourceMediaWriter(
        streamEpoch = 93,
        queueCapacity = 1,
        send = {
            if (writeNumber.incrementAndGet() == 1) true else {
                blockedBorrowed = it
                blockedWrite.countDown()
                while (releaseWrite.count > 0) {
                    try { releaseWrite.await() } catch (_: InterruptedException) {}
                }
                true
            }
        },
        frame = ::plainFrame,
        requestKeyframe = {},
        fatal = { _, _ -> },
    )
    check(blockingWriter.start(StandardSourceVideoConfiguration(640, 480, 30)) {})
    while (writeNumber.get() == 0) Thread.sleep(1)
    val blockingUnit = StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 9_000,
    )
    check(blockingWriter.offer(blockingUnit) && blockingUnit.isReleased)
    check(blockedWrite.await(2, TimeUnit.SECONDS)) { "VIDEO write did not block" }
    val queuedUnit = StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65, 1), true, presentationTimeUs = 10_000,
    )
    check(blockingWriter.offer(queuedUnit) && queuedUnit.isReleased)
    val backpressured = StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65, 2), true, presentationTimeUs = 11_000,
    )
    check(!deliverStandardEncodedAccessUnit(backpressured, blockingWriter::offer) &&
        backpressured.isReleased && backpressured.bytes.all { it == 0.toByte() }) {
        "writer backpressure retained the rejected normalized AU"
    }
    val closeDone = CountDownLatch(1)
    Thread({ blockingWriter.close(); closeDone.countDown() }, "writer-close-check").start()
    val returnedBeforeWrite = closeDone.await(800, TimeUnit.MILLISECONDS)
    releaseWrite.countDown()
    check(closeDone.await(2, TimeUnit.SECONDS)) { "writer close did not finish after send returned" }
    check(!returnedBeforeWrite) { "writer close returned while send could still use the ledger" }
    check(checkNotNull(blockedBorrowed).all { it == 0.toByte() }) {
        "blocking source write retained its frame after send returned"
    }
    check(blockingWriter.snapshotAtCloseForTesting().pending == 0L)
    retryableWriterFinalization()
    retryableSessionMediaOwnerClose()
    throwingStartCleansUpInReverseOrder()
    recoveryAnchorAndIdrUseOneOrderedWrite()
    sameSessionGeometryConfigBarrier()
    println("ok: media writer orders video_config before v2 VIDEO and serializes all socket writes")
    println("ok: Rust media ledger conserves every AU across submit/drop and terminal close")
    println("ok: blocking send must exit before writer close frees the Rust ledger")
    println("ok: media writer and Session owner retain failed cleanup for an exact retry")
    println("ok: throwing writer start is cleaned up before Session ownership is cleared")
}

private fun waitForWipe(values: List<ByteArray>) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(2)
    while (values.any { bytes -> bytes.any { it != 0.toByte() } } &&
        System.nanoTime() < deadline) Thread.yield()
    check(values.isNotEmpty() && values.all { bytes -> bytes.all { it == 0.toByte() } }) {
        "source writer retained a normal submitted frame"
    }
}

private fun threadStartFailureKeepsTheExactLedgerOwned() {
    var closes = 0
    val owner = StandardSourceSessionMediaOwner({ true }, {}, { _, _ -> }, {}, ::plainFrame,
        writerFactory = { epoch ->
        StandardSourceMediaWriter(epoch, send = { true }, frame = ::plainFrame,
            requestKeyframe = {}, fatal = { _, _ -> },
            threadStarter = { error("synthetic thread start failure") }, ledgerCloser = {
                closes += 1
                if (closes == 1) error("synthetic thread-start rollback failure")
                it.close()
            })
    })
    check(!owner.begin(301, StandardSourceVideoConfiguration(16, 16, 1)) {})
    check(closes == 1) { "thread-start rollback did not attempt its exact media ledger" }
    owner.close()
    check(closes == 2) { "thread start failure did not retain its exact media ledger for retry" }
    owner.close()
    check(closes == 2) { "thread start failure double-freed its exact media ledger" }
}
