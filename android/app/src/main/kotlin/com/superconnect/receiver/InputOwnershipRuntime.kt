package com.superconnect.receiver

internal enum class InputOwnershipState(val nativeValue: Int) {
    Local(0), Arming(1), Remote(2), Releasing(3);

    companion object {
        fun fromNative(value: Long): InputOwnershipState =
            entries.firstOrNull { it.nativeValue.toLong() == value }
                ?: error("invalid Rust input ownership state")
    }
}

internal enum class InputOwnershipKind(val nativeValue: Int) {
    Key(1), Pointer(2),
}

internal data class InputOwnershipSnapshot(
    val state: InputOwnershipState,
    val generation: Long,
)

/**
 * Single-owner Android driver for `ScInputOwnership`. Kotlin only executes platform effects: the
 * already-mounted Android capture seam is armed/released synchronously and the reliable reset is
 * admitted to the active socket. Rust alone decides ownership phase, operation IDs and whether an
 * input sequence may be forwarded.
 */
class InputOwnershipRuntime internal constructor(
    private val sendRemoteReset: (Long, String) -> Boolean,
    private val installCapture: () -> Boolean = { true },
    private val releaseCapture: () -> Unit = {},
    private val onStateChanged: (Long, InputOwnershipState) -> Unit = { _, _ -> },
    private val onFatal: (Long, Int) -> Unit = { _, _ -> },
) : AutoCloseable {
    private var handle = InputOwnershipNative.nativeNew(FIRST_ACTION_ID)
    private var state = InputOwnershipState.Local
    private var generation = 0L
    private var nextSequence = 1L
    private var releaseReason = DEFAULT_RELEASE_REASON
    private var closed = false

    init {
        check(handle != 0L) { "Rust input ownership handle was not created" }
    }

    @Synchronized
    internal fun begin(newGeneration: Long) {
        if (closed || newGeneration <= 0) return
        drive(apply(EVENT_BEGIN, generation = newGeneration))
    }

    @Synchronized
    internal fun owns(expectedGeneration: Long): Boolean =
        !closed && expectedGeneration > 0 && expectedGeneration == generation &&
            state == InputOwnershipState.Remote

    /** Returns true only for the exact `ForwardInput` effect emitted for this call. */
    @Synchronized
    internal fun routeInput(kind: InputOwnershipKind, expectedGeneration: Long = generation): Boolean {
        if (!owns(expectedGeneration) || nextSequence <= 0) {
            return false
        }
        val sequence = nextSequence
        nextSequence = if (sequence == Long.MAX_VALUE) 0 else sequence + 1
        return drive(
            apply(EVENT_INPUT, value = kind.nativeValue, generation = generation, sequence = sequence),
            expectedSequence = sequence,
            expectedKind = kind,
        )
    }

    @Synchronized
    internal fun escapeGesture(reason: String) {
        if (closed || generation <= 0 ||
            (state != InputOwnershipState.Arming && state != InputOwnershipState.Remote)) return
        releaseReason = reason.ifBlank { DEFAULT_RELEASE_REASON }
        val type = if (state == InputOwnershipState.Arming) EVENT_RELEASE_REQUESTED else EVENT_ESCAPE
        drive(apply(type, generation = generation))
    }

    @Synchronized
    internal fun releaseRequested(reason: String) {
        if (closed || generation <= 0 ||
            (state != InputOwnershipState.Arming && state != InputOwnershipState.Remote)) return
        releaseReason = reason.ifBlank { DEFAULT_RELEASE_REASON }
        drive(apply(EVENT_RELEASE_REQUESTED, generation = generation))
    }

    @Synchronized
    internal fun connectionLost(lostGeneration: Long) {
        if (closed || lostGeneration <= 0) return
        if (lostGeneration == generation) releaseReason = DISCONNECT_REASON
        drive(apply(EVENT_CONNECTION_LOST, generation = lostGeneration))
    }

    @Synchronized
    internal fun snapshot(): InputOwnershipSnapshot {
        if (closed || handle == 0L) return InputOwnershipSnapshot(InputOwnershipState.Local, 0)
        val raw = InputOwnershipNative.nativeSnapshot(handle)
        check(raw.size == SNAPSHOT_FIELDS) { "invalid Rust input ownership snapshot" }
        return InputOwnershipSnapshot(InputOwnershipState.fromNative(raw[0]), raw[1])
    }

    @Synchronized
    override fun close() {
        if (closed) return
        if (generation > 0) {
            releaseReason = APPLICATION_EXIT_REASON
            drive(apply(EVENT_CONNECTION_LOST, generation = generation))
        }
        releaseCaptureSafely()
        val owned = handle
        handle = 0
        closed = true
        state = InputOwnershipState.Local
        generation = 0
        nextSequence = 1
        if (owned != 0L) InputOwnershipNative.nativeFree(owned)
    }

    private fun apply(
        type: Int,
        value: Int = 0,
        generation: Long,
        sequence: Long = 0,
        driverOperationId: Long = 0,
        remoteResetId: Long = 0,
    ): List<Effect> {
        if (handle == 0L) return emptyList()
        val raw = InputOwnershipNative.nativeApply(
            handle, type, value, generation, sequence, driverOperationId, remoteResetId,
        )
        check(raw.size == EFFECT_RECORD_FIELDS && raw[0] in 0..MAX_EFFECTS.toLong()) {
            "invalid Rust input ownership effect record"
        }
        return (0 until raw[0].toInt()).map { index ->
            val offset = 1 + index * EFFECT_FIELDS
            Effect(
                type = raw[offset].toInt(), value = raw[offset + 1].toInt(),
                generation = raw[offset + 2], sequence = raw[offset + 3],
                driverOperationId = raw[offset + 4], remoteResetId = raw[offset + 5],
            )
        }
    }

    private fun drive(
        initial: List<Effect>,
        expectedSequence: Long = 0,
        expectedKind: InputOwnershipKind? = null,
    ): Boolean {
        val pending = ArrayDeque<Effect>().apply { addAll(initial) }
        var forwarded = false
        while (pending.isNotEmpty()) {
            val effect = pending.removeFirst()
            when (effect.type) {
                EFFECT_INSTALL_DRIVER -> {
                    val installed = runCatching(installCapture).getOrDefault(false)
                    pending.addAll(apply(
                        if (installed) EVENT_DRIVER_READY else EVENT_DRIVER_FAILED,
                        generation = effect.generation,
                        driverOperationId = effect.driverOperationId,
                    ))
                }
                EFFECT_FORWARD_INPUT -> {
                    if (effect.generation == generation && effect.sequence == expectedSequence &&
                        effect.value == expectedKind?.nativeValue) forwarded = true
                }
                EFFECT_SEND_REMOTE_RESET -> {
                    val sent = runCatching { sendRemoteReset(effect.generation, releaseReason) }.getOrDefault(false)
                    pending.addAll(apply(
                        EVENT_RESET_SETTLED,
                        value = if (sent) RESET_SENT else RESET_TRANSPORT_UNAVAILABLE,
                        generation = effect.generation,
                        remoteResetId = effect.remoteResetId,
                    ))
                }
                EFFECT_RELEASE_DRIVER -> {
                    releaseCaptureSafely()
                    pending.addAll(apply(
                        EVENT_DRIVER_RELEASED,
                        generation = effect.generation,
                        driverOperationId = effect.driverOperationId,
                    ))
                }
                EFFECT_OWNERSHIP_CHANGED -> {
                    val changed = InputOwnershipState.fromNative(effect.value.toLong())
                    state = changed
                    generation = if (changed == InputOwnershipState.Local) 0 else effect.generation
                    if (changed == InputOwnershipState.Arming) nextSequence = 1
                    if (changed == InputOwnershipState.Local) releaseReason = DEFAULT_RELEASE_REASON
                    runCatching { onStateChanged(effect.generation, changed) }
                }
                EFFECT_FATAL -> runCatching { onFatal(effect.generation, effect.value) }
                else -> error("unknown Rust input ownership effect ${effect.type}")
            }
        }
        return forwarded
    }

    private fun releaseCaptureSafely() {
        runCatching(releaseCapture)
    }

    private data class Effect(
        val type: Int,
        val value: Int,
        val generation: Long,
        val sequence: Long,
        val driverOperationId: Long,
        val remoteResetId: Long,
    )

    private companion object {
        const val FIRST_ACTION_ID = 1L
        const val DEFAULT_RELEASE_REASON = "release"
        const val DISCONNECT_REASON = "disconnect"
        const val APPLICATION_EXIT_REASON = "application_exit"

        const val EVENT_BEGIN = 1
        const val EVENT_DRIVER_READY = 2
        const val EVENT_DRIVER_FAILED = 3
        const val EVENT_INPUT = 4
        const val EVENT_ESCAPE = 5
        const val EVENT_RELEASE_REQUESTED = 6
        const val EVENT_CONNECTION_LOST = 7
        const val EVENT_DRIVER_RELEASED = 8
        const val EVENT_RESET_SETTLED = 9

        const val EFFECT_INSTALL_DRIVER = 1
        const val EFFECT_FORWARD_INPUT = 2
        const val EFFECT_SEND_REMOTE_RESET = 3
        const val EFFECT_RELEASE_DRIVER = 4
        const val EFFECT_OWNERSHIP_CHANGED = 5
        const val EFFECT_FATAL = 6

        const val RESET_SENT = 1
        const val RESET_TRANSPORT_UNAVAILABLE = 2
        const val MAX_EFFECTS = 4
        const val EFFECT_FIELDS = 6
        const val EFFECT_RECORD_FIELDS = 1 + MAX_EFFECTS * EFFECT_FIELDS
        const val SNAPSHOT_FIELDS = 2
    }
}
