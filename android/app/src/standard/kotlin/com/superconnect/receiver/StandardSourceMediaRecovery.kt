package com.superconnect.receiver

import com.superconnect.protocol.Channel
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.ScheduledExecutorService
import java.util.concurrent.TimeUnit

internal sealed interface StandardSourceMediaRecoveryEffect {
    data class Pause(val generation: Long, val recoveryId: Long) : StandardSourceMediaRecoveryEffect
    data class Request(val generation: Long, val recoveryId: Long, val attempt: Int) : StandardSourceMediaRecoveryEffect
    data class Submit(val identity: MediaRecoveryIdentity) : StandardSourceMediaRecoveryEffect
    data class Arm(val generation: Long, val recoveryId: Long, val timerId: Long, val attempt: Int) : StandardSourceMediaRecoveryEffect
    data class Cancel(val generation: Long, val recoveryId: Long, val timerId: Long) : StandardSourceMediaRecoveryEffect
    data class Resume(val identity: MediaRecoveryIdentity) : StandardSourceMediaRecoveryEffect
    data class Fallback(val generation: Long, val recoveryId: Long?, val reason: Int) : StandardSourceMediaRecoveryEffect
    data class Recovered(val identity: MediaRecoveryIdentity) : StandardSourceMediaRecoveryEffect
}

internal data class StandardSourceMediaRecoverySnapshot(
    val state: Int,
    val auxiliaryActive: Boolean,
    val generation: Long,
    val recoveryId: Long?,
    val timerId: Long?,
    val sourceFrameId: Long?,
    val attempt: Int?,
)

/** Serialized Android binding for the portable reliable-anchor reducer. */
internal class StandardSourceMediaRecoveryRuntime(
    generation: Long,
    private val effects: (StandardSourceMediaRecoveryEffect) -> Unit,
    private val freeHandle: (Long) -> Unit = MediaRecoveryNative::nativeFree,
) : AutoCloseable {
    private var handle = MediaRecoveryNative.nativeNew(generation, 3, 1, 1)
    private var closed = false

    init { check(handle != 0L) { "Rust source media recovery handle was not created" } }

    @Synchronized fun lossDetected() = apply(EVENT_LOSS_DETECTED, generation = generation())
    @Synchronized fun anchorPrepared(identity: MediaRecoveryIdentity) = apply(
        EVENT_ANCHOR_PREPARED, identity.generation, identity.recoveryId, source = identity.sourceFrameId,
    )
    @Synchronized fun localSubmitted(identity: MediaRecoveryIdentity) = apply(
        EVENT_LOCAL_SUBMITTED, identity.generation, identity.recoveryId, source = identity.sourceFrameId,
    )
    @Synchronized fun receiverAccepted(identity: MediaRecoveryIdentity) = apply(
        EVENT_RECEIVER_ACCEPTED, identity.generation, identity.recoveryId, source = identity.sourceFrameId,
    )
    @Synchronized fun receiverOutput(identity: MediaRecoveryIdentity) = apply(
        EVENT_RECEIVER_OUTPUT, identity.generation, identity.recoveryId, source = identity.sourceFrameId,
    )
    @Synchronized fun timeout(generation: Long, recoveryId: Long, timerId: Long) = apply(
        EVENT_TIMEOUT, generation, recoveryId, timer = timerId,
    )
    @Synchronized fun routeUnavailable() = apply(EVENT_ROUTE_UNAVAILABLE, generation = generation())

    @Synchronized fun pendingAnchor(sourceFrameId: Long): MediaRecoveryIdentity? {
        requireOpen()
        val snapshot = snapshot()
        val recoveryId = snapshot.recoveryId ?: return null
        if (snapshot.state != STATE_ANCHOR_REQUESTED || snapshot.generation == 0L) return null
        val identity = MediaRecoveryIdentity(snapshot.generation, recoveryId, sourceFrameId)
        anchorPrepared(identity)
        return identity.takeIf { snapshot().sourceFrameId == sourceFrameId }
    }

    /**
     * Advances the reducer and synchronously materializes the exact anchor requested by Core.
     * Keeping preparation inside this owner prevents a driver-side pending slot from crossing
     * the encoder, session-dispatch, and timeout threads.
     */
    @Synchronized fun <T> pendingAnchor(
        sourceFrameId: Long,
        prepare: (MediaRecoveryIdentity) -> T?,
    ): T? {
        val identity = pendingAnchor(sourceFrameId) ?: return null
        return prepare(identity)
    }

    @Synchronized fun snapshot(): StandardSourceMediaRecoverySnapshot {
        requireOpen()
        val raw = MediaRecoveryNative.nativeSnapshot(handle)
        check(raw.size == 8 && raw[7] == 1L) { "invalid Rust source media recovery snapshot" }
        return StandardSourceMediaRecoverySnapshot(
            state = raw[0].toInt(), auxiliaryActive = raw[1] == 1L, generation = raw[2],
            recoveryId = raw[3].takeUnless { it == 0L }, timerId = raw[4].takeUnless { it == 0L },
            sourceFrameId = raw[5].takeUnless { it == 0L }, attempt = raw[6].toInt().takeUnless { it == 0 },
        )
    }

    @Synchronized override fun close() {
        if (closed) return
        val owned = handle
        freeHandle(owned)
        handle = 0L
        closed = true
    }

    private fun generation(): Long = snapshot().generation

    private fun apply(
        type: Int,
        generation: Long,
        recoveryId: Long = 0,
        timer: Long = 0,
        source: Long = 0,
    ) {
        requireOpen()
        val raw = MediaRecoveryNative.nativeApply(handle, type, generation, recoveryId, timer, source)
        check(raw.isNotEmpty() && raw[0] in 0..3 && raw.size == 1 + raw[0].toInt() * 8) {
            "invalid Rust source media recovery effects"
        }
        repeat(raw[0].toInt()) { index -> effects(decode(raw, 1 + index * 8)) }
    }

    private fun decode(raw: LongArray, offset: Int): StandardSourceMediaRecoveryEffect {
        val type = raw[offset].toInt()
        val generation = raw[offset + 2]
        val recoveryId = raw[offset + 3]
        val timerId = raw[offset + 4]
        val source = raw[offset + 5]
        return when (type) {
            EFFECT_PAUSE -> StandardSourceMediaRecoveryEffect.Pause(generation, recoveryId)
            EFFECT_REQUEST -> StandardSourceMediaRecoveryEffect.Request(generation, recoveryId, raw[offset + 1].toInt())
            EFFECT_SUBMIT -> StandardSourceMediaRecoveryEffect.Submit(
                MediaRecoveryIdentity(generation, recoveryId, source))
            EFFECT_ARM -> StandardSourceMediaRecoveryEffect.Arm(generation, recoveryId, timerId, raw[offset + 1].toInt())
            EFFECT_CANCEL -> StandardSourceMediaRecoveryEffect.Cancel(generation, recoveryId, timerId)
            EFFECT_RESUME -> StandardSourceMediaRecoveryEffect.Resume(
                MediaRecoveryIdentity(generation, recoveryId, source))
            EFFECT_FALLBACK -> StandardSourceMediaRecoveryEffect.Fallback(generation, recoveryId.takeUnless { it == 0L }, raw[offset + 1].toInt())
            EFFECT_RECOVERED -> StandardSourceMediaRecoveryEffect.Recovered(
                MediaRecoveryIdentity(generation, recoveryId, source))
            else -> error("invalid Rust source media recovery effect type=$type")
        }
    }

    private fun requireOpen() = check(!closed && handle != 0L) { "source media recovery runtime is closed" }

    companion object {
        const val EVENT_LOSS_DETECTED = 1
        const val EVENT_ANCHOR_PREPARED = 2
        const val EVENT_LOCAL_SUBMITTED = 3
        const val EVENT_RECEIVER_ACCEPTED = 4
        const val EVENT_RECEIVER_OUTPUT = 5
        const val EVENT_TIMEOUT = 6
        const val EVENT_ROUTE_UNAVAILABLE = 8
        const val STATE_ACTIVE = 1
        const val STATE_ANCHOR_REQUESTED = 2
        const val STATE_AWAITING_LOCAL_SUBMISSION = 3
        const val STATE_AWAITING_RECEIVER_ACCEPTANCE = 4
        const val STATE_AWAITING_ANCHOR_OUTPUT = 5
        const val STATE_FALLBACK_RELIABLE = 6
        private const val EFFECT_PAUSE = 1
        private const val EFFECT_REQUEST = 2
        private const val EFFECT_SUBMIT = 3
        private const val EFFECT_ARM = 4
        private const val EFFECT_CANCEL = 5
        private const val EFFECT_RESUME = 6
        private const val EFFECT_FALLBACK = 7
        private const val EFFECT_RECOVERED = 8
    }
}

/** Owns the one outstanding Android Source recovery timeout without touching the UI thread. */
internal class StandardSourceMediaRecoveryTimer(
    private val scheduler: ScheduledExecutorService,
    private val fire: (Long, Long, Long) -> Unit,
) : AutoCloseable {
    private var task: ScheduledFuture<*>? = null

    fun arm(generation: Long, recoveryId: Long, timerId: Long) {
        task?.cancel(false)
        task = scheduler.schedule({ fire(generation, recoveryId, timerId) }, 900, TimeUnit.MILLISECONDS)
    }

    fun cancel() {
        task?.cancel(false)
        task = null
    }

    override fun close() = cancel()
}

/** Owns one source media-recovery reducer, its timer, and synchronous anchor materialization. */
internal class StandardSourceMediaRecoveryOwner(
    private val scheduler: ScheduledExecutorService,
    private val dispatch: ((() -> Unit) -> Unit),
    private val isTerminal: () -> Boolean,
    private val sealFrame: (Int, Int, ByteArray) -> ByteArray,
    private val requestKeyframe: () -> Unit,
    private val log: (String) -> Unit,
) : AutoCloseable {
    private val lock = Any()
    private var runtime: StandardSourceMediaRecoveryRuntime? = null
    private var timer: StandardSourceMediaRecoveryTimer? = null

    fun isActive(): Boolean = synchronized(lock) { runtime != null }

    internal fun snapshotForTesting(): StandardSourceMediaRecoverySnapshot? = synchronized(lock) {
        runtime?.snapshot()
    }

    internal fun timeoutForTesting(generation: Long, recoveryId: Long, timerId: Long) =
        synchronized(lock) { runtime?.timeout(generation, recoveryId, timerId) }

    fun begin(streamEpoch: Long) = synchronized(lock) {
        check(runtime == null) { "source media recovery is already active" }
        val created = StandardSourceMediaRecoveryRuntime(streamEpoch, ::applyEffect)
        try {
            val createdTimer = StandardSourceMediaRecoveryTimer(scheduler, ::timeout)
            runtime = created
            timer = createdTimer
        } catch (error: Throwable) {
            created.close()
            throw error
        }
    }

    fun request() = synchronized(lock) {
        val owned = runtime
        if (owned == null || owned.snapshot().state ==
            StandardSourceMediaRecoveryRuntime.STATE_FALLBACK_RELIABLE) {
            requestKeyframe()
        } else {
            owned.lossDetected()
        }
    }

    fun receiverAccepted(identity: MediaRecoveryIdentity) = synchronized(lock) {
        runtime?.receiverAccepted(identity)
    }

    fun receiverOutput(identity: MediaRecoveryIdentity) = synchronized(lock) {
        runtime?.receiverOutput(identity)
    }

    fun prepareAnchor(sourceFrameId: Long): StandardSourcePreparedRecovery? = synchronized(lock) {
        if (isTerminal()) return@synchronized null
        val owned = runtime ?: return@synchronized null
        owned.pendingAnchor(sourceFrameId) { identity ->
            val payload = MediaRecoveryNative.encode(MediaRecoveryWireType.Anchor, identity)
            if (payload == null) {
                owned.routeUnavailable()
                null
            } else {
                try {
                    StandardSourcePreparedRecovery(
                        identity, sealFrame(Channel.CONTROL.value, 0, payload))
                } finally {
                    payload.fill(0)
                }
            }
        }
    }

    fun localSubmitted(identity: MediaRecoveryIdentity) = synchronized(lock) {
        if (!isTerminal()) runtime?.localSubmitted(identity)
    }

    private fun timeout(generation: Long, recoveryId: Long, timerId: Long) {
        dispatch {
            synchronized(lock) {
                if (!isTerminal()) runtime?.timeout(generation, recoveryId, timerId)
            }
        }
    }

    private fun applyEffect(effect: StandardSourceMediaRecoveryEffect) = synchronized(lock) {
        when (effect) {
            is StandardSourceMediaRecoveryEffect.Pause -> log(
                "media recovery paused generation=${effect.generation} recovery=${effect.recoveryId}")
            is StandardSourceMediaRecoveryEffect.Request -> requestKeyframe()
            is StandardSourceMediaRecoveryEffect.Submit -> log(
                "media recovery anchor selected source=${effect.identity.sourceFrameId}")
            is StandardSourceMediaRecoveryEffect.Arm -> timer?.arm(
                effect.generation, effect.recoveryId, effect.timerId)
            is StandardSourceMediaRecoveryEffect.Cancel -> timer?.cancel()
            is StandardSourceMediaRecoveryEffect.Resume -> log(
                "media recovery resumed source=${effect.identity.sourceFrameId}")
            is StandardSourceMediaRecoveryEffect.Fallback -> log(
                "media recovery fallback reason=${effect.reason}")
            is StandardSourceMediaRecoveryEffect.Recovered -> log(
                "media recovery output barrier complete source=${effect.identity.sourceFrameId}")
        }
    }

    override fun close() {
        val owned = synchronized(lock) {
            val result = runtime to timer
            runtime = null
            timer = null
            result
        }
        owned.second?.close()
        owned.first?.close()
    }
}
