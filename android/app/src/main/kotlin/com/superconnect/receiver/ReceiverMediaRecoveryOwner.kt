package com.superconnect.receiver

/**
 * Serial Android owner for one received media binding. Core owns enhanced correlation state;
 * this adapter only maps authenticated wire identities and actual MediaCodec completion facts.
 */
internal class ReceiverMediaRecoveryOwner(initialDecoderGeneration: Long) : AutoCloseable {
    private val lock = Any()
    private var handle = MediaReceiverRecoveryNative.nativeNew(initialDecoderGeneration)
    private var closed = false

    fun onMarker(identity: MediaRecoveryIdentity, targetDecoderGeneration: Long): MediaReceiverRecoveryResult =
        synchronized(lock) {
            checkOpen()
            applyLocked(
                type = EVENT_MARKER,
                keyframe = false,
                decoderGeneration = targetDecoderGeneration,
                streamEpoch = identity.generation,
                recoveryId = identity.recoveryId,
                sourceFrameId = identity.sourceFrameId,
            )
        }

    /** Ordinary legacy/v1 media has no complete v2 identity and remains outside this reducer. */
    fun onFrame(frame: ReceivedVideoAccessUnit, decoderGeneration: Long): MediaReceiverRecoveryResult? =
        synchronized(lock) {
            checkOpen()
            if (frame.streamEpoch == 0L || frame.sourceFrameId == 0L) return@synchronized null
            applyLocked(
                type = EVENT_FRAME,
                keyframe = frame.isKeyframe,
                decoderGeneration = decoderGeneration,
                streamEpoch = frame.streamEpoch,
                recoveryId = 0L,
                sourceFrameId = frame.sourceFrameId,
            )
        }

    /** The callback is invoked only after MediaCodec.queueInputBuffer succeeds. */
    fun onDecoderSubmit(fact: DecoderFrameFact): MediaReceiverRecoveryResult? =
        completion(EVENT_ACCEPTED, fact)

    /** The callback is invoked only after a matching MediaCodec output is dequeued. */
    fun onDecoderOutput(fact: DecoderFrameFact): MediaReceiverRecoveryResult? =
        completion(EVENT_OUTPUT, fact)

    /** Decoder-only replacement preserves Core epoch and completed watermarks. */
    fun onDecoderReset(decoderGeneration: Long): MediaReceiverRecoveryResult =
        synchronized(lock) {
            checkOpen()
            applyLocked(
                type = EVENT_DECODER_RESET,
                keyframe = false,
                decoderGeneration = decoderGeneration,
                streamEpoch = 0L,
                recoveryId = 0L,
                sourceFrameId = 0L,
            )
        }

    override fun close() {
        synchronized(lock) {
            if (closed) return
            closed = true
            val owned = handle
            handle = 0L
            if (owned != 0L) MediaReceiverRecoveryNative.nativeFree(owned)
        }
    }

    private fun completion(type: Int, fact: DecoderFrameFact): MediaReceiverRecoveryResult? =
        synchronized(lock) {
            if (closed || handle == 0L) return@synchronized null
            val binding = fact.recoveryBinding ?: return@synchronized null
            if (fact.generation != binding.decoderGeneration ||
                fact.sourceFrameId != binding.sourceFrameId
            ) return@synchronized null
            applyLocked(
                type = type,
                keyframe = false,
                decoderGeneration = binding.decoderGeneration,
                streamEpoch = binding.streamEpoch,
                recoveryId = binding.recoveryId,
                sourceFrameId = binding.sourceFrameId,
            )
        }

    private fun applyLocked(
        type: Int,
        keyframe: Boolean,
        decoderGeneration: Long,
        streamEpoch: Long,
        recoveryId: Long,
        sourceFrameId: Long,
    ): MediaReceiverRecoveryResult {
        check(handle != 0L) { "receiver media recovery owner is closed" }
        return MediaReceiverRecoveryNative.apply(
            MediaReceiverRecoveryEvent(
                handle, type, keyframe, decoderGeneration, streamEpoch, recoveryId, sourceFrameId,
            ),
        )
    }

    private fun checkOpen() = check(!closed && handle != 0L) {
        "receiver media recovery owner is closed"
    }

    private companion object {
        const val EVENT_MARKER = 1
        const val EVENT_FRAME = 2
        const val EVENT_ACCEPTED = 3
        const val EVENT_OUTPUT = 4
        const val EVENT_DECODER_RESET = 5
    }
}
