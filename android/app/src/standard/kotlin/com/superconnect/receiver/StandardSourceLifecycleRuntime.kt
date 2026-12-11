package com.superconnect.receiver

internal enum class StandardSourceLifecyclePhase(val nativeValue: Long) {
    Idle(1), Running(2), Stopping(3), Stopped(4);

    companion object {
        fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue == value }
            ?: error("invalid Rust source lifecycle phase")
    }
}

internal enum class StandardSourceLifecycleRejection(val nativeValue: Long) {
    AlreadyRunning(1), GenerationExhausted(2);

    companion object {
        fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue == value }
            ?: error("invalid Rust source lifecycle rejection")
    }
}

internal sealed interface StandardSourceLifecycleEffect {
    data class StartDrivers(val generation: ULong) : StandardSourceLifecycleEffect
    data class StopDrivers(val generation: ULong) : StandardSourceLifecycleEffect
    data class Stopped(val generation: ULong?) : StandardSourceLifecycleEffect
    data class Rejected(
        val reason: StandardSourceLifecycleRejection,
        val generation: ULong?,
    ) : StandardSourceLifecycleEffect
}

internal data class StandardSourceLifecycleSnapshot(
    val phase: StandardSourceLifecyclePhase,
    val activeGeneration: ULong?,
    val lastGeneration: ULong,
)

/** Android owns drivers; Rust alone decides generation, callback admission, and stop completion. */
internal interface StandardSourceLifecyclePlatformDriver {
    fun startDrivers(generation: ULong)
    fun stopDrivers(generation: ULong)
    fun stopped(generation: ULong?)
}

/** Serialized single owner of exactly one opaque ScSourceLifecycleV1 handle. */
internal class StandardSourceLifecycleRuntime(
    private val driver: StandardSourceLifecyclePlatformDriver,
    firstGeneration: ULong = 1u,
    private val freeHandle: (Long) -> Unit = StandardSourceLifecycleNative::nativeFree,
) : AutoCloseable {
    private var handle: Long
    private var closed = false

    init {
        require(firstGeneration != 0uL) { "source generation must be nonzero" }
        handle = StandardSourceLifecycleNative.nativeNew(firstGeneration.toLong())
        check(handle != 0L) { "Rust source lifecycle handle was not created" }
    }

    @Synchronized
    fun start(): StandardSourceLifecycleEffect? = apply(START_REQUESTED, 0u)

    @Synchronized
    fun requestStop(): StandardSourceLifecycleEffect? = apply(STOP_REQUESTED, 0u)

    /** The driver must call this only after capture, codec, queue, and transport output have drained. */
    @Synchronized
    fun driversDrained(generation: ULong): StandardSourceLifecycleEffect? {
        require(generation != 0uL) { "drained generation must be nonzero" }
        return apply(STOP_DRAINED, generation)
    }

    /** Every asynchronous driver callback must pass this fence before touching source state. */
    @Synchronized
    fun acceptsCallback(generation: ULong): Boolean {
        requireOpen()
        require(generation != 0uL) { "callback generation must be nonzero" }
        return StandardSourceLifecycleNative.nativeAcceptsCallback(handle, generation.toLong())
    }

    @Synchronized
    fun snapshot(): StandardSourceLifecycleSnapshot {
        requireOpen()
        return decodeSnapshot(StandardSourceLifecycleNative.nativeSnapshot(handle))
    }

    /** Closing a live driver graph is forbidden: stop and explicit drain must complete first. */
    @Synchronized
    override fun close() {
        if (closed) return
        val phase = decodeSnapshot(StandardSourceLifecycleNative.nativeSnapshot(handle)).phase
        check(phase == StandardSourceLifecyclePhase.Idle || phase == StandardSourceLifecyclePhase.Stopped) {
            "source drivers must explicitly drain before lifecycle close"
        }
        val owned = handle
        freeHandle(owned)
        handle = 0; closed = true
    }

    private fun apply(type: Int, generation: ULong): StandardSourceLifecycleEffect? {
        requireOpen()
        val effect = decodeEffect(
            StandardSourceLifecycleNative.nativeApply(handle, type, generation.toLong()),
        )
        when (effect) {
            is StandardSourceLifecycleEffect.StartDrivers -> driver.startDrivers(effect.generation)
            is StandardSourceLifecycleEffect.StopDrivers -> driver.stopDrivers(effect.generation)
            is StandardSourceLifecycleEffect.Stopped -> driver.stopped(effect.generation)
            is StandardSourceLifecycleEffect.Rejected, null -> Unit
        }
        return effect
    }

    private fun requireOpen() {
        check(!closed && handle != 0L) { "source lifecycle runtime is closed" }
    }

    private fun decodeEffect(raw: LongArray): StandardSourceLifecycleEffect? {
        if (raw.isEmpty()) return null
        check(raw.size == EFFECT_FIELDS) { "invalid Rust source lifecycle effect record" }
        val generation = raw[2].toULong().takeUnless { it == 0uL }
        return when (raw[0]) {
            START_DRIVERS.toLong() -> {
                check(raw[1] == 0L && generation != null)
                StandardSourceLifecycleEffect.StartDrivers(generation)
            }
            STOP_DRIVERS.toLong() -> {
                check(raw[1] == 0L && generation != null)
                StandardSourceLifecycleEffect.StopDrivers(generation)
            }
            STOPPED.toLong() -> {
                check(raw[1] == 0L)
                StandardSourceLifecycleEffect.Stopped(generation)
            }
            REJECTED.toLong() -> {
                val reason = StandardSourceLifecycleRejection.fromNative(raw[1])
                check(
                    (reason == StandardSourceLifecycleRejection.AlreadyRunning && generation != null) ||
                        (reason == StandardSourceLifecycleRejection.GenerationExhausted && generation == null),
                )
                StandardSourceLifecycleEffect.Rejected(reason, generation)
            }
            else -> error("invalid Rust source lifecycle effect")
        }
    }

    private fun decodeSnapshot(raw: LongArray): StandardSourceLifecycleSnapshot {
        check(raw.size == SNAPSHOT_FIELDS && raw[3] == 1L) {
            "invalid Rust source lifecycle snapshot record"
        }
        val phase = StandardSourceLifecyclePhase.fromNative(raw[0])
        val active = raw[1].toULong().takeUnless { it == 0uL }
        val last = raw[2].toULong()
        when (phase) {
            StandardSourceLifecyclePhase.Running, StandardSourceLifecyclePhase.Stopping ->
                check(active != null && active == last)
            StandardSourceLifecyclePhase.Idle, StandardSourceLifecyclePhase.Stopped -> check(active == null)
        }
        return StandardSourceLifecycleSnapshot(phase, active, last)
    }

    private companion object {
        const val START_REQUESTED = 1
        const val STOP_REQUESTED = 2
        const val STOP_DRAINED = 3
        const val START_DRIVERS = 1
        const val STOP_DRIVERS = 2
        const val STOPPED = 3
        const val REJECTED = 4
        const val EFFECT_FIELDS = 3
        const val SNAPSHOT_FIELDS = 4
    }
}
