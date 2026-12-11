package com.superconnect.receiver

internal enum class ReceiverPresentationPhase(val nativeValue: Int) {
    Idle(1), Listening(2), Authenticating(3), AwaitingApproval(4), PreparingMedia(5),
    AwaitingAnchor(6), Streaming(7), Recovering(8), Degraded(9), Failed(10);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver presentation phase") }
}

internal enum class ReceiverPresentationControl(val nativeValue: Int) {
    Unavailable(0), Local(1), Arming(2), Remote(3), Releasing(4);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver presentation control") }
}

internal enum class ReceiverPresentationTone(val nativeValue: Int) {
    Neutral(1), Busy(2), Waiting(3), Success(4), Failure(5);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver presentation tone") }
}

internal enum class ReceiverPresentationReason(val nativeValue: Int) {
    None(0), WirelessEndpointChanged(1), ListenerRetry(2), ListenerBindFailed(3),
    DecoderBacklog(4), DecoderInputFailure(5), DecoderFatal(6), DecoderRebuildFailed(7),
    UdpFallback(8), SessionClosed(9), SessionFailed(10), SoftwareVideoPath(11),
    InputFailure(12), ApprovalRejected(13);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver presentation reason") }
}

internal enum class ReceiverPresentationAction(val nativeValue: Int) {
    None(0), RebindWirelessListener(1), RetryListener(2), RequestAnchor(3),
    RebuildDecoderAndRequestAnchor(4), FallBackToReliableTransport(5), ResumeListening(6);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver presentation action") }
}

internal enum class ReceiverProjection(val nativeValue: Int) {
    Extend(1), Mirror(2), Primary(3);
    companion object { fun fromNative(value: Long) = entries.singleOrNull { it.nativeValue.toLong() == value }
        ?: error("invalid receiver projection") }
}

internal data class ReceiverPresentationSnapshot(
    val phase: ReceiverPresentationPhase,
    val control: ReceiverPresentationControl,
    val tone: ReceiverPresentationTone,
    val reason: ReceiverPresentationReason,
    val action: ReceiverPresentationAction,
    val noticeReason: ReceiverPresentationReason,
    val noticeAction: ReceiverPresentationAction,
    val projection: ReceiverProjection,
    val mediaProgressPhase: ReceiverProgressPhase,
    val mediaBottleneck: ReceiverProgressBottleneck,
    val mediaFatalReason: Int,
    val generation: Long,
    val progressRevision: Long,
    val videoWidth: Int,
    val videoHeight: Int,
    val retryDelayMs: Int,
    val listenerReady: Boolean,
    val anchorDecoded: Boolean,
    val anchorPresented: Boolean,
    val showsVideo: Boolean,
    val outputPathKnown: Boolean,
    val softwareVideoPath: Boolean,
    val inputReturnSupported: Boolean,
)

internal data class ReceiverPresentationUpdate(
    val accepted: Boolean,
    val changed: Boolean,
    val rejection: Int,
    val snapshot: ReceiverPresentationSnapshot,
)

/** Observed platform fact only. No UI state transition or executable recovery lives here. */
internal data class ReceiverPresentationFact(
    val type: Int,
    val generation: Long = 0,
    val reason: ReceiverPresentationReason = ReceiverPresentationReason.None,
    val first: Int = 0,
    val second: Int = 0,
    val third: Int = 0,
    val revision: Long = 0,
    val primary: Boolean = false,
) {
    companion object {
        fun listenerStarting() = ReceiverPresentationFact(1)
        fun listenerListening() = ReceiverPresentationFact(2)
        fun listenerRebinding(anotherRouteReady: Boolean) = ReceiverPresentationFact(
            3, reason = ReceiverPresentationReason.WirelessEndpointChanged, primary = anotherRouteReady)
        fun listenerRetryScheduled(delayMs: Int, anotherRouteReady: Boolean) =
            ReceiverPresentationFact(4, first = delayMs, primary = anotherRouteReady)
        fun listenerFailed() = ReceiverPresentationFact(5)
        fun admissionAccepted(generation: Long) = ReceiverPresentationFact(6, generation)
        fun admissionAwaitingApproval(generation: Long) = ReceiverPresentationFact(7, generation)
        fun admissionAuthenticated(generation: Long) = ReceiverPresentationFact(8, generation)
        fun admissionRejected(generation: Long) = ReceiverPresentationFact(9, generation)
        fun capabilityCommitted(generation: Long, projection: ReceiverProjection) =
            ReceiverPresentationFact(10, generation, first = projection.nativeValue)
        fun sessionReady(generation: Long) = ReceiverPresentationFact(11, generation)
        fun sessionClosed(generation: Long) = ReceiverPresentationFact(12, generation)
        fun sessionFailed(generation: Long) = ReceiverPresentationFact(13, generation)
        fun mediaConfigured(generation: Long, width: Int, height: Int) =
            ReceiverPresentationFact(14, generation, first = width, second = height)
        fun mediaAwaitingAnchor(generation: Long, reason: ReceiverPresentationReason) =
            ReceiverPresentationFact(15, generation, reason)
        fun mediaAnchorDecoded(generation: Long) = ReceiverPresentationFact(16, generation)
        fun mediaAnchorPresented(generation: Long) = ReceiverPresentationFact(17, generation)
        fun mediaRecoveryStarted(generation: Long, reason: ReceiverPresentationReason) =
            ReceiverPresentationFact(18, generation, reason)
        fun mediaHealthy(generation: Long, zeroCopy: Boolean) =
            ReceiverPresentationFact(19, generation, primary = zeroCopy)
        fun mediaDegraded(generation: Long, reason: ReceiverPresentationReason) =
            ReceiverPresentationFact(20, generation, reason)
        fun mediaFailed(generation: Long, reason: ReceiverPresentationReason) =
            ReceiverPresentationFact(21, generation, reason)
        fun mediaProgress(generation: Long, progress: ReceiverProgressSnapshot, revision: Long) =
            ReceiverPresentationFact(22, generation, first = progress.phase.nativeValue,
                second = progress.bottleneck.nativeValue, third = progress.fatalReason,
                revision = revision)
        fun inputLocal(generation: Long) = ReceiverPresentationFact(23, generation)
        fun inputArming(generation: Long) = ReceiverPresentationFact(24, generation)
        fun inputRemote(generation: Long) = ReceiverPresentationFact(25, generation)
        fun inputReleasing(generation: Long) = ReceiverPresentationFact(26, generation)
        fun inputUnavailable(generation: Long) = ReceiverPresentationFact(27, generation)
        fun inputFailed(generation: Long) = ReceiverPresentationFact(28, generation)
    }
}

/** Serial adapter around exactly one opaque Rust presentation handle. */
internal class ReceiverPresentationRuntime(
    inputReturnSupported: Boolean = true,
) : AutoCloseable {
    @Volatile var onSnapshot: ((ReceiverPresentationSnapshot) -> Unit)? = null
    private val lock = Any()
    private var handle = ReceiverPresentationNative.nativeNew(inputReturnSupported)
    private var closed = false

    init { check(handle != 0L) { "Rust receiver presentation handle was not created" } }

    fun apply(fact: ReceiverPresentationFact): ReceiverPresentationUpdate {
        val update = synchronized(lock) {
            check(!closed && handle != 0L) { "receiver presentation runtime is closed" }
            decodeUpdate(ReceiverPresentationNative.nativeApply(
                handle, fact.type, fact.reason.nativeValue, fact.first, fact.second, fact.third,
                if (fact.primary) 1 else 0, fact.generation, fact.revision))
        }
        if (update.changed) onSnapshot?.invoke(update.snapshot)
        return update
    }

    fun snapshot(): ReceiverPresentationSnapshot = synchronized(lock) {
        check(!closed && handle != 0L) { "receiver presentation runtime is closed" }
        decodeSnapshot(ReceiverPresentationNative.nativeSnapshot(handle), 0)
    }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            val owned = handle
            handle = 0
            closed = true
            if (owned != 0L) ReceiverPresentationNative.nativeFree(owned)
        }
    }

    private fun decodeUpdate(raw: LongArray): ReceiverPresentationUpdate {
        check(raw.size == UPDATE_FIELDS && raw[0] in 0..1 && raw[1] in 0..1 && raw[2] in 0..6) {
            "invalid Rust receiver presentation update record"
        }
        return ReceiverPresentationUpdate(raw[0] == 1L, raw[1] == 1L, raw[2].toInt(),
            decodeSnapshot(raw, 3))
    }

    private fun decodeSnapshot(raw: LongArray, offset: Int): ReceiverPresentationSnapshot {
        check(raw.size >= offset + SNAPSHOT_FIELDS && raw[offset + 17] == 1L) {
            "invalid Rust receiver presentation snapshot record"
        }
        val flags = raw[offset + 11]
        check((flags and SNAPSHOT_FLAGS.inv()) == 0L && raw[offset + 10] in 0..4) {
            "invalid Rust receiver presentation snapshot values"
        }
        return ReceiverPresentationSnapshot(
            ReceiverPresentationPhase.fromNative(raw[offset]),
            ReceiverPresentationControl.fromNative(raw[offset + 1]),
            ReceiverPresentationTone.fromNative(raw[offset + 2]),
            ReceiverPresentationReason.fromNative(raw[offset + 3]),
            ReceiverPresentationAction.fromNative(raw[offset + 4]),
            ReceiverPresentationReason.fromNative(raw[offset + 5]),
            ReceiverPresentationAction.fromNative(raw[offset + 6]),
            ReceiverProjection.fromNative(raw[offset + 7]),
            ReceiverProgressPhase.fromNative(raw[offset + 8]),
            ReceiverProgressBottleneck.fromNative(raw[offset + 9]),
            raw[offset + 10].toInt(), raw[offset + 12], raw[offset + 13],
            raw[offset + 14].toInt(), raw[offset + 15].toInt(), raw[offset + 16].toInt(),
            (flags and 1) != 0L, (flags and 2) != 0L, (flags and 4) != 0L,
            (flags and 8) != 0L, (flags and 16) != 0L, (flags and 32) != 0L,
            (flags and 64) != 0L,
        )
    }

    private companion object {
        const val SNAPSHOT_FIELDS = 18
        const val UPDATE_FIELDS = 21
        const val SNAPSHOT_FLAGS = 0x7fL
    }
}
