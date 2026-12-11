package com.superconnect.receiver

/** Remote receiver facts only; none of these values represent local source readiness/presentation. */
internal data class StandardSourceReceiverProgress(
    val sessionGeneration: Long,
    val decoderGeneration: Long,
    val receiverComplete: Long,
    val decoderSubmitted: Long,
    val decoderOutput: Long,
    val renderCalled: Long,
    val lastReceiverCompleteFrameId: Long,
    val lastDecoderSubmittedFrameId: Long,
    val lastDecoderOutputFrameId: Long,
    val lastRenderCalledFrameId: Long,
    val awaitingKeyframe: Boolean,
)

internal enum class StandardSourceReceiverProgressRejection {
    Malformed,
    OutOfPhase,
    StaleGeneration,
    Duplicate,
    CounterRegression,
}

/** Immutable inspection value published with the source Session snapshot. */
internal data class StandardSourceReceiverProgressSnapshot(
    val latest: StandardSourceReceiverProgress?,
    val lastRejection: StandardSourceReceiverProgressRejection?,
    val rejectedRecords: Long,
) {
    companion object {
        val Empty = StandardSourceReceiverProgressSnapshot(null, null, 0)
    }
}

internal sealed interface StandardSourceReceiverProgressDecode {
    data class Accepted(val value: StandardSourceReceiverProgress) : StandardSourceReceiverProgressDecode
    data class Rejected(
        val reason: StandardSourceReceiverProgressRejection,
    ) : StandardSourceReceiverProgressDecode
}

/** Thin projection over the canonical Rust schema-v1 codec. */
internal object StandardSourceReceiverProgressCodec {
    fun decode(source: ByteArray): StandardSourceReceiverProgressDecode {
        if (source.size > MAX_LENGTH) return malformed()
        val fields = try {
            ReceiverProgressNative.nativeDecodeWire(source)
        } catch (_: RuntimeException) {
            null
        }
        if (fields == null || fields.size != FIELD_COUNT) return malformed()
        return StandardSourceReceiverProgressDecode.Accepted(StandardSourceReceiverProgress(
            fields[0], fields[1], fields[2], fields[3], fields[4], fields[5],
            fields[6], fields[7], fields[8], fields[9], fields[10] != 0L,
        ))
    }

    private fun malformed() = StandardSourceReceiverProgressDecode.Rejected(
        StandardSourceReceiverProgressRejection.Malformed,
    )

    private const val FIELD_COUNT = 11
    private const val MAX_LENGTH = 1_024
}

/** One-session latest-value owner. Rejected diagnostics replace no state and command no effects. */
internal class StandardSourceReceiverProgressOwner {
    private var ownerGeneration = 0L
    private var remoteSessionGeneration = 0L
    private var latest: StandardSourceReceiverProgress? = null
    private var lastRejection: StandardSourceReceiverProgressRejection? = null
    private var rejectedRecords = 0L

    /** Local owner token only; the first valid record separately binds receiver-local generation. */
    fun begin(generation: Long): Boolean {
        if (generation !in 1..UINT32_MAX) return false
        ownerGeneration = generation
        clearInspection()
        return true
    }

    fun receive(
        source: ByteArray,
        phase: StandardSourceSessionPhase,
    ): StandardSourceReceiverProgressRejection? {
        if (phase != StandardSourceSessionPhase.Ready && phase != StandardSourceSessionPhase.Streaming) {
            return reject(StandardSourceReceiverProgressRejection.OutOfPhase)
        }
        return when (val decoded = StandardSourceReceiverProgressCodec.decode(source)) {
            is StandardSourceReceiverProgressDecode.Rejected -> reject(decoded.reason)
            is StandardSourceReceiverProgressDecode.Accepted -> accept(decoded.value)
        }
    }

    fun reject(reason: StandardSourceReceiverProgressRejection): StandardSourceReceiverProgressRejection {
        if (rejectedRecords < Long.MAX_VALUE) rejectedRecords += 1
        lastRejection = reason
        return reason
    }

    fun snapshot(): StandardSourceReceiverProgressSnapshot = StandardSourceReceiverProgressSnapshot(
        latest, lastRejection, rejectedRecords,
    )

    fun disconnect() {
        ownerGeneration = 0
        clearInspection()
    }

    private fun accept(value: StandardSourceReceiverProgress): StandardSourceReceiverProgressRejection? {
        val previous = latest
        if (ownerGeneration == 0L ||
            (remoteSessionGeneration != 0L && value.sessionGeneration != remoteSessionGeneration) ||
            (previous != null && value.decoderGeneration < previous.decoderGeneration)) {
            return reject(StandardSourceReceiverProgressRejection.StaleGeneration)
        }
        if (value == previous) return reject(StandardSourceReceiverProgressRejection.Duplicate)
        if (previous != null && value.decoderGeneration == previous.decoderGeneration &&
            value.counts().zip(previous.counts()).any { it.first < it.second }) {
            return reject(StandardSourceReceiverProgressRejection.CounterRegression)
        }
        if (remoteSessionGeneration == 0L) remoteSessionGeneration = value.sessionGeneration
        latest = value
        lastRejection = null
        return null
    }

    private fun StandardSourceReceiverProgress.counts(): List<Long> = listOf(
        receiverComplete, decoderSubmitted, decoderOutput, renderCalled,
    )

    private fun clearInspection() {
        remoteSessionGeneration = 0
        latest = null
        lastRejection = null
        rejectedRecords = 0
    }

    private companion object {
        const val UINT32_MAX = 4_294_967_295L
    }
}
