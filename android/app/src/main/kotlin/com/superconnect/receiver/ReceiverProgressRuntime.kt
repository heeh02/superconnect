package com.superconnect.receiver

internal enum class ReceiverProgressPhase(val nativeValue: Int) {
    AwaitingAnchor(1), Active(2), Recovering(3), Fatal(4);

    companion object {
        fun fromNative(value: Long): ReceiverProgressPhase =
            entries.firstOrNull { it.nativeValue.toLong() == value }
                ?: error("invalid receiver progress phase")
    }
}

internal enum class ReceiverProgressFatalReason(val nativeValue: Int) {
    Decoder(1), Renderer(2), Surface(3), Internal(4),
}

internal enum class ReceiverProgressBottleneck(val nativeValue: Int) {
    None(0), AwaitingAnchor(1), DecoderSubmit(2), DecoderOutput(3),
    RenderCalled(4), Presented(5), Fatal(6);

    companion object {
        fun fromNative(value: Long): ReceiverProgressBottleneck =
            entries.firstOrNull { it.nativeValue.toLong() == value }
                ?: error("invalid receiver progress bottleneck")
    }
}

internal data class ReceiverProgressSnapshot(
    val phase: ReceiverProgressPhase,
    val fatalReason: Int,
    val bottleneck: ReceiverProgressBottleneck,
    val trackedFrames: Int,
    val inFlightFrames: Int,
    val generation: Long,
    val phaseAgeUs: Long,
    val stageCounts: LongArray,
    val latestSourceFrameIds: LongArray,
    val lastStageLatencyUs: LongArray,
    val maxStageLatencyUs: LongArray,
    val ignoredCounts: LongArray,
    val bottleneckSourceFrameId: Long,
    val bottleneckAgeUs: Long,
    val resetCount: Long,
    val recoveryCount: Long,
    val fatalCount: Long,
) {
    val receiverCompleteCount: Long get() = stageCounts[0]
    val decoderSubmitCount: Long get() = stageCounts[1]
    val decoderOutputCount: Long get() = stageCounts[2]
    val renderCalledCount: Long get() = stageCounts[3]
    val presentedCount: Long get() = stageCounts[4]
}

/**
 * Serial adapter around one Rust progress handle. Android supplies only observed facts; Rust owns
 * phase, anchor activation, stale-generation rejection, counters and bottleneck classification.
 */
internal class ReceiverProgressRuntime(
    private val nowUs: () -> Long = { System.nanoTime() / 1_000L },
) : AutoCloseable {
    @Volatile var onPhaseChanged: ((ReceiverProgressSnapshot) -> Unit)? = null

    private val lock = Any()
    private var handle = 0L
    private var generation = 0L
    private var lastPhase: ReceiverProgressPhase? = null
    private var closed = false

    fun beginSession(): Long {
        val update = synchronized(lock) {
            check(!closed) { "receiver progress runtime is closed" }
            if (handle != 0L) return@synchronized null
            generation = nextGeneration(generation)
            handle = ReceiverProgressNative.nativeNew(MAX_TRACKED_FRAMES, generation, clockNow())
            check(handle != 0L) { "Rust receiver progress handle was not created" }
            pullLocked()
        }
        publishPhase(update)
        return if (update == null) 0L else synchronized(lock) { generation }
    }

    fun endSession() {
        synchronized(lock) {
            if (handle != 0L) ReceiverProgressNative.nativeFree(handle)
            handle = 0L
            lastPhase = null
        }
    }

    fun currentGeneration(): Long = synchronized(lock) { if (handle == 0L) 0L else generation }

    fun resetDecoderGeneration(): Long {
        val update = synchronized(lock) {
            if (handle == 0L) return@synchronized null
            generation = nextGeneration(generation)
            applyLocked(EVENT_RESET, false, 0, generation, 0)
        }
        publishPhase(update)
        return synchronized(lock) { if (handle == 0L) 0L else generation }
    }

    fun receiverComplete(generation: Long, sourceFrameId: Long, anchor: Boolean) =
        stage(EVENT_RECEIVER_COMPLETE, generation, sourceFrameId, anchor)

    fun decoderSubmit(generation: Long, sourceFrameId: Long) =
        stage(EVENT_DECODER_SUBMIT, generation, sourceFrameId)

    fun decoderOutput(generation: Long, sourceFrameId: Long) =
        stage(EVENT_DECODER_OUTPUT, generation, sourceFrameId)

    fun renderCalled(generation: Long, sourceFrameId: Long) =
        stage(EVENT_RENDER_CALLED, generation, sourceFrameId)

    /** Called only from a Surface/Choreographer-backed presentation callback. */
    fun presented(generation: Long, sourceFrameId: Long) =
        stage(EVENT_PRESENTED, generation, sourceFrameId)

    fun recoveryStarted(generation: Long) = lifecycle(EVENT_RECOVERY, generation)

    fun fatal(generation: Long, reason: ReceiverProgressFatalReason) {
        val update = synchronized(lock) {
            if (handle == 0L || generation <= 0) return@synchronized null
            applyLocked(EVENT_FATAL, false, reason.nativeValue, generation, 0)
        }
        publishPhase(update)
    }

    fun snapshot(): ReceiverProgressSnapshot? = synchronized(lock) {
        if (handle == 0L) null else pullLocked()
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            if (handle != 0L) ReceiverProgressNative.nativeFree(handle)
            handle = 0L
            lastPhase = null
            closed = true
        }
    }

    private fun stage(type: Int, generation: Long, sourceFrameId: Long, anchor: Boolean = false) {
        if (generation <= 0 || sourceFrameId <= 0) return
        val update = synchronized(lock) {
            if (handle == 0L) return@synchronized null
            applyLocked(type, anchor, 0, generation, sourceFrameId)
        }
        publishPhase(update)
    }

    private fun lifecycle(type: Int, generation: Long) {
        if (generation <= 0) return
        val update = synchronized(lock) {
            if (handle == 0L) return@synchronized null
            applyLocked(type, false, 0, generation, 0)
        }
        publishPhase(update)
    }

    private fun applyLocked(
        type: Int,
        anchor: Boolean,
        fatalReason: Int,
        eventGeneration: Long,
        sourceFrameId: Long,
    ): ReceiverProgressSnapshot? {
        val effect = ReceiverProgressNative.nativeApply(
            handle, type, anchor, fatalReason, eventGeneration, sourceFrameId, clockNow(),
        )
        check(effect.size == EFFECT_FIELDS && effect[EFFECT_API] == 1L) {
            "invalid Rust receiver progress effect record"
        }
        val phaseMayHaveChanged = effect[EFFECT_TYPE] == EFFECT_PHASE_CHANGED ||
            effect[EFFECT_TYPE] == EFFECT_FATAL_LATCHED ||
            (effect[EFFECT_FLAGS] and FLAG_ANCHOR_ACTIVATED) != 0L
        return if (phaseMayHaveChanged) pullLocked() else null
    }

    private fun pullLocked(): ReceiverProgressSnapshot {
        val raw = ReceiverProgressNative.nativeSnapshot(handle, clockNow())
        check(raw.size == SNAPSHOT_FIELDS && raw[SNAPSHOT_API] == 1L) {
            "invalid Rust receiver progress snapshot record"
        }
        return ReceiverProgressSnapshot(
            phase = ReceiverProgressPhase.fromNative(raw[0]),
            fatalReason = raw[1].toInt(),
            bottleneck = ReceiverProgressBottleneck.fromNative(raw[2]),
            trackedFrames = raw[3].toInt(),
            inFlightFrames = raw[4].toInt(),
            generation = raw[5],
            phaseAgeUs = raw[7],
            stageCounts = raw.copyOfRange(9, 14),
            latestSourceFrameIds = raw.copyOfRange(14, 19),
            lastStageLatencyUs = raw.copyOfRange(24, 28),
            maxStageLatencyUs = raw.copyOfRange(28, 32),
            ignoredCounts = raw.copyOfRange(32, 41),
            bottleneckSourceFrameId = raw[41],
            bottleneckAgeUs = raw[43],
            resetCount = raw[44],
            recoveryCount = raw[45],
            fatalCount = raw[46],
        )
    }

    private fun publishPhase(snapshot: ReceiverProgressSnapshot?) {
        if (snapshot == null) return
        val callback = synchronized(lock) {
            if (snapshot.phase == lastPhase) null else {
                lastPhase = snapshot.phase
                onPhaseChanged
            }
        }
        callback?.invoke(snapshot)
    }

    private fun clockNow(): Long = nowUs().coerceAtLeast(1L)

    private fun nextGeneration(previous: Long): Long {
        check(previous < Long.MAX_VALUE) { "receiver progress generation exhausted" }
        return previous + 1L
    }

    private companion object {
        const val MAX_TRACKED_FRAMES = 64
        const val EVENT_RECEIVER_COMPLETE = 1
        const val EVENT_DECODER_SUBMIT = 2
        const val EVENT_DECODER_OUTPUT = 3
        const val EVENT_RENDER_CALLED = 4
        const val EVENT_PRESENTED = 5
        const val EVENT_RECOVERY = 7
        const val EVENT_FATAL = 8
        const val EVENT_RESET = 9
        const val EFFECT_PHASE_CHANGED = 2L
        const val EFFECT_FATAL_LATCHED = 3L
        const val FLAG_ANCHOR_ACTIVATED = 2L
        const val EFFECT_FIELDS = 11
        const val EFFECT_TYPE = 0
        const val EFFECT_FLAGS = 6
        const val EFFECT_API = 10
        const val SNAPSHOT_FIELDS = 48
        const val SNAPSHOT_API = 47
    }
}
