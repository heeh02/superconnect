package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameFlags
import com.superconnect.protocol.VideoFrameMeta
import com.superconnect.protocol.VideoMetaFields
import java.util.concurrent.ArrayBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

internal data class StandardSourceVideoConfiguration(
    val width: Int,
    val height: Int,
    val refreshRate: Int,
) {
    init {
        require(width in 16..8192 && width % 2 == 0)
        require(height in 16..8192 && height % 2 == 0)
        require(refreshRate in 1..120)
    }

}

internal data class StandardSourcePreparedRecovery(
    val identity: MediaRecoveryIdentity,
    val control: ByteArray,
)

/**
 * The sole post-Ready write owner. Codec callbacks enqueue complete AUs and never touch OutputStream.
 * A bounded queue plus the Rust ledger makes every encoded AU end as submitted or dropped exactly once.
 */
internal class StandardSourceMediaWriter(
    private val streamEpoch: Long,
    queueCapacity: Int = DEFAULT_QUEUE_CAPACITY,
    private val send: (ByteArray) -> Boolean,
    private val frame: (Int, Int, ByteArray) -> ByteArray,
    private val requestKeyframe: () -> Unit,
    private val fatal: (String, StandardSourceSessionFailure) -> Unit,
    private val submitted: () -> Unit = {},
    private val recoveryAnchor: (Long) -> StandardSourcePreparedRecovery? = { null },
    private val recoverySubmitted: (MediaRecoveryIdentity) -> Unit = {},
    private val beforeStart: () -> Unit = {},
    private val threadStarter: (Thread) -> Unit = Thread::start,
    private val ledgerCloser: (StandardSourceMediaLedger) -> Unit = { it.close() },
) : AutoCloseable {
    private sealed interface Work {
        data class Configuration(val frame: ByteArray, val completion: (Boolean) -> Unit) : Work
        data class AccessUnit(
            val token: Long,
            val frame: ByteArray,
            val sourceFrameId: Long,
            val recovery: StandardSourcePreparedRecovery? = null,
        ) : Work
    }

    init { require(streamEpoch > 0) { "stream epoch must be nonzero" } }

    private val capacity = queueCapacity.coerceIn(1, MAX_QUEUE_CAPACITY)
    private val queue = ArrayBlockingQueue<Work>(capacity)
    private val ledger = StandardSourceMediaLedger(streamEpoch, capacity + 1)
    private val started = AtomicBoolean(false)
    private val closing = AtomicBoolean(false)
    private val fatalSent = AtomicBoolean(false)
    private val stateLock = Any()
    private var sourceFrameId = 0L
    private var accessUnitSeq = 0L
    private var lastCaptureTime = 0L
    private var awaitingKeyframe = true
    /** Blocks old-geometry AUs after the config barrier until the replacement encoder is live. */
    private var reconfigurationPending = false
    private var finalizationAttempts = 0L
    private var finalizationQueue: java.util.ArrayDeque<Work.AccessUnit>? = null
    private var finalSnapshot: StandardSourceMediaLedgerSnapshot? = null
    private val worker = Thread(::run, "sc-standard-source-media-writer").apply { isDaemon = true }

    fun start(configuration: StandardSourceVideoConfiguration, configured: () -> Unit): Boolean {
        beforeStart()
        if (!started.compareAndSet(false, true) || closing.get()) return false
        val work = try {
            val payload = VideoConfigWireNative.encode(CanonicalVideoConfig(
                configuration.width, configuration.height, configuration.refreshRate,
                lowLatency = false,
            )) ?: error("canonical video_config encode failed")
            try {
                Work.Configuration(frame(Channel.CONTROL.value, 0, payload), { sent ->
                    if (sent) configured()
                })
            }
            finally { payload.fill(0) }
        } catch (error: Throwable) {
            closing.set(true)
            throw error
        }
        try { threadStarter(worker) } catch (error: Throwable) {
            closing.set(true)
            work.frame.fill(0)
            throw error
        }
        val queued = synchronized(stateLock) { !closing.get() && queue.offer(work) }
        if (!queued) {
            work.frame.fill(0)
            fail("video_config queue unavailable")
            return false
        }
        return true
    }

    /** Queues same-session geometry metadata after already admitted old frames. */
    fun reconfigure(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean {
        if (!started.get() || closing.get()) return false
        val work = try {
            val payload = VideoConfigWireNative.encode(CanonicalVideoConfig(
                configuration.width, configuration.height, configuration.refreshRate,
                lowLatency = false,
            )) ?: error("canonical video_config encode failed")
            try {
                Work.Configuration(frame(Channel.CONTROL.value, 0, payload), configured)
            } finally { payload.fill(0) }
        } catch (error: Throwable) {
            fail("video_config reconfigure failed: ${error.javaClass.simpleName}")
            return false
        }
        val queued = synchronized(stateLock) {
            if (closing.get() || reconfigurationPending) false
            else {
                reconfigurationPending = true
                if (queue.offer(work)) true else {
                    reconfigurationPending = false
                    false
                }
            }
        }
        if (!queued) {
            work.frame.fill(0)
            return false
        }
        return true
    }

    /** Reopens AU admission only after the replacement encoder has been installed. */
    fun resumeAfterReconfigure(): Boolean = synchronized(stateLock) {
        if (closing.get() || !reconfigurationPending) return false
        reconfigurationPending = false
        true
    }

    fun offer(accessUnit: StandardEncodedAccessUnit): Boolean {
        if (!started.get() || closing.get() || accessUnit.isReleased) return false
        if (accessUnit.bytes.isEmpty() || accessUnit.bytes.size > MAX_ACCESS_UNIT_BYTES) {
            fail("invalid H264 access-unit size")
            return false
        }
        var fatalReason: String? = null
        var needsSync = false
        val prepared = try { synchronized(stateLock) {
            if (reconfigurationPending) return@synchronized null
            if (sourceFrameId >= UINT32_MAX || accessUnitSeq >= UINT32_MAX) {
                fatalReason = "media identity exhausted"
                return@synchronized null
            }
            val nextSourceFrameId = sourceFrameId + 1
            val nextAccessUnitSeq = accessUnitSeq + 1
            val rawCaptureTime = (accessUnit.presentationTimeUs / 1_000L)
                .coerceAtLeast(1) and UINT32_MAX
            if (lastCaptureTime >= UINT32_MAX) {
                fatalReason = "media capture time exhausted"
                return@synchronized null
            }
            val captureTime = maxOf(lastCaptureTime + 1, rawCaptureTime)
            if (captureTime > UINT32_MAX) {
                fatalReason = "media capture time exhausted"
                return@synchronized null
            }
            val token = ledger.record(nextSourceFrameId, accessUnit.bytes.size, captureTime)
            sourceFrameId = nextSourceFrameId
            accessUnitSeq = nextAccessUnitSeq
            lastCaptureTime = captureTime
            if (token == null) {
                awaitingKeyframe = true
                needsSync = true
                return@synchronized null
            }
            if (awaitingKeyframe && !accessUnit.isKeyframe) {
                ledger.dropped(token, StandardSourceMediaLedger.DROP_BACKPRESSURE)
                return@synchronized null
            }
            if (accessUnit.isKeyframe) awaitingKeyframe = false
            var metadata: ByteArray? = null
            var payload: ByteArray? = null
            try {
                metadata = VideoFrameMeta.encode(VideoMetaFields(
                    wireVersion = 2,
                    isSynthetic = false,
                    isKeyframe = accessUnit.isKeyframe,
                    sourceFrameId = nextSourceFrameId,
                    captureTimeMs = captureTime,
                    accessUnitSeq = nextAccessUnitSeq,
                    streamEpoch = streamEpoch,
                ))
                payload = checkNotNull(metadata) + accessUnit.bytes
                val flags = if (accessUnit.isKeyframe) FrameFlags.KEYFRAME else 0
                Work.AccessUnit(
                    token, frame(Channel.VIDEO.value, flags, checkNotNull(payload)), nextSourceFrameId)
            } catch (error: Throwable) {
                ledger.dropped(token, StandardSourceMediaLedger.DROP_ROUTE_UNAVAILABLE)
                awaitingKeyframe = true
                throw error
            } finally {
                metadata?.fill(0)
                payload?.fill(0)
            }
        } } catch (error: Throwable) {
            fatalReason = "media frame construction failed: ${error.javaClass.simpleName}"
            null
        }
        fatalReason?.let { fail(it); return false }
        if (needsSync) requestKeyframe()
        if (prepared == null) return false
        val withRecovery = if (accessUnit.isKeyframe) {
            try {
                recoveryAnchor(prepared.sourceFrameId)?.let { prepared.copy(recovery = it) }
                    ?: prepared
            } catch (error: Throwable) {
                fatal("recovery anchor preparation failed: ${error.javaClass.simpleName}",
                    StandardSourceSessionFailure.ProtocolIncompatible)
                synchronized(stateLock) {
                    ledger.dropped(prepared.token, StandardSourceMediaLedger.DROP_ROUTE_UNAVAILABLE)
                    awaitingKeyframe = true
                }
                prepared.frame.fill(0)
                return false
            }
        } else prepared
        val queued = synchronized(stateLock) {
            if (!closing.get() && queue.offer(withRecovery)) return@synchronized true
            try {
                ledger.dropped(withRecovery.token, StandardSourceMediaLedger.DROP_BACKPRESSURE)
                awaitingKeyframe = true
            } finally {
                withRecovery.frame.fill(0)
                withRecovery.recovery?.control?.fill(0)
            }
            false
        }
        if (queued) {
            check(accessUnit.release()) { "accepted source AU ownership was already released" }
            return true
        }
        requestKeyframe()
        return false
    }

    fun snapshot(): StandardSourceMediaLedgerSnapshot = synchronized(stateLock) { ledger.snapshot() }

    internal fun snapshotAtCloseForTesting(): StandardSourceMediaLedgerSnapshot =
        synchronized(stateLock) { finalSnapshot ?: ledger.snapshot() }

    private fun run() {
        try {
            while (!closing.get() || queue.isNotEmpty()) {
                val work = try { queue.poll(50, TimeUnit.MILLISECONDS) }
                catch (_: InterruptedException) { null } ?: continue
                when (work) {
                    is Work.Configuration -> {
                        try {
                            val sent = !closing.get() && send(work.frame)
                            work.completion(sent)
                            if (!sent) {
                                synchronized(stateLock) { reconfigurationPending = false }
                                fail("video_config write failed", StandardSourceSessionFailure.Network)
                            }
                        } finally {
                            work.frame.fill(0)
                        }
                    }
                    is Work.AccessUnit -> {
                        var success = false
                        var accounted = false
                        try {
                            success = !closing.get() &&
                                sendMediaWork(work)
                            synchronized(stateLock) {
                                if (success) ledger.submitted(work.token)
                                else ledger.dropped(work.token,
                                    StandardSourceMediaLedger.DROP_ROUTE_UNAVAILABLE)
                            }
                            accounted = true
                            if (success) {
                                work.recovery?.let { recoverySubmitted(it.identity) }
                                submitted()
                            }
                            else fail("VIDEO write failed", StandardSourceSessionFailure.Network)
                        } catch (error: Throwable) {
                            if (!accounted) synchronized(stateLock) {
                                ledger.dropped(work.token,
                                    StandardSourceMediaLedger.DROP_ROUTE_UNAVAILABLE)
                            }
                            throw error
                        } finally {
                            work.frame.fill(0)
                            work.recovery?.control?.fill(0)
                        }
                    }
                }
            }
        } catch (error: Throwable) {
            if (!closing.get()) fail("media writer failed: ${error.javaClass.simpleName}")
        } finally {
            finalizeLedger()
        }
    }

    private fun fail(
        reason: String,
        classification: StandardSourceSessionFailure = StandardSourceSessionFailure.ProtocolIncompatible,
    ) {
        closing.set(true)
        if (fatalSent.compareAndSet(false, true)) fatal(reason, classification)
    }

    /** One writer call keeps the recovery CONTROL immediately before its reliable IDR. */
    private fun sendMediaWork(work: Work.AccessUnit): Boolean {
        val recovery = work.recovery ?: return send(work.frame)
        val combined = ByteArray(recovery.control.size + work.frame.size)
        return try {
            recovery.control.copyInto(combined)
            work.frame.copyInto(combined, recovery.control.size)
            send(combined)
        } finally {
            combined.fill(0)
        }
    }

    internal fun closeAndDrain(timeoutMs: Long): Boolean {
        require(timeoutMs >= 0) { "media writer drain timeout must be nonnegative" }
        val attemptsBeforeClose = finalizationAttemptCount()
        closing.set(true)
        if (worker.isAlive) worker.interrupt()
        if (Thread.currentThread() === worker || !joinWorker(timeoutMs)) return false
        return finishClose(attemptsBeforeClose)
    }

    override fun close() {
        val attemptsBeforeClose = finalizationAttemptCount()
        closing.set(true)
        if (worker.isAlive) worker.interrupt()
        check(Thread.currentThread() !== worker) { "media writer close awaits worker unwind" }
        var interrupted = false
        while (worker.isAlive) {
            try { worker.join() } catch (_: InterruptedException) { interrupted = true }
        }
        if (interrupted) Thread.currentThread().interrupt()
        check(finishClose(attemptsBeforeClose)) { "media writer ledger did not finalize" }
    }

    private fun joinWorker(timeoutMs: Long): Boolean {
        if (!worker.isAlive) return true
        val budgetNanos = TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        val startNanos = System.nanoTime()
        while (worker.isAlive) {
            val elapsed = System.nanoTime() - startNanos
            if (elapsed >= budgetNanos) return false
            val remaining = budgetNanos - elapsed
            val millis = TimeUnit.NANOSECONDS.toMillis(remaining)
            val nanos = (remaining - TimeUnit.MILLISECONDS.toNanos(millis)).toInt()
            try { worker.join(millis, nanos) } catch (_: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return true
    }

    private fun finalizationAttemptCount(): Long =
        synchronized(stateLock) { finalizationAttempts }

    private fun finishClose(attemptsBeforeClose: Long): Boolean = synchronized(stateLock) {
        finalSnapshot != null || if (finalizationAttempts != attemptsBeforeClose) false
        else finalizeLedgerLocked()
    }

    private fun finalizeLedger(): Boolean = synchronized(stateLock) { finalizeLedgerLocked() }

    private fun finalizeLedgerLocked(): Boolean {
        if (finalSnapshot != null) return true
        finalizationAttempts += 1
        return try {
            if (finalizationQueue == null) {
                val remaining = mutableListOf<Work>()
                queue.drainTo(remaining)
                remaining.filterIsInstance<Work.Configuration>().forEach { it.frame.fill(0) }
                finalizationQueue = java.util.ArrayDeque(remaining.filterIsInstance<Work.AccessUnit>())
            }
            val retained = checkNotNull(finalizationQueue)
            while (retained.isNotEmpty()) {
                val work = retained.first
                try {
                    ledger.dropped(work.token, StandardSourceMediaLedger.DROP_DISCONNECTED)
                } finally {
                    work.frame.fill(0)
                    work.recovery?.control?.fill(0)
                }
                retained.removeFirst()
            }
            ledgerCloser(ledger)
            val snapshot = ledger.snapshot()
            check(snapshot.isConserved && snapshot.pending == 0L) {
                "media writer ledger is not quiescent"
            }
            finalSnapshot = snapshot
            finalizationQueue = null
            true
        } catch (_: Throwable) {
            false
        }
    }

    companion object {
        private const val DEFAULT_QUEUE_CAPACITY = 8
        private const val MAX_QUEUE_CAPACITY = 64
        internal const val MAX_ACCESS_UNIT_BYTES = 8 * 1024 * 1024
        private const val UINT32_MAX = 0xffff_ffffL
    }
}
