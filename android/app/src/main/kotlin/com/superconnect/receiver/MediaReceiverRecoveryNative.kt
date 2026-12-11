package com.superconnect.receiver

/** JNI boundary for the Core-owned receiver marker-to-decoder correlation reducer. */
internal object MediaReceiverRecoveryNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Superconnect receiver recovery ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(decoderGeneration: Long): Long
    external fun nativeApply(
        handle: Long,
        type: Int,
        keyframe: Boolean,
        decoderGeneration: Long,
        streamEpoch: Long,
        recoveryId: Long,
        sourceFrameId: Long,
    ): LongArray
    external fun nativeFree(handle: Long)

    fun apply(event: MediaReceiverRecoveryEvent): MediaReceiverRecoveryResult {
        val value = nativeApply(
            event.handle,
            event.type,
            event.keyframe,
            event.decoderGeneration,
            event.streamEpoch,
            event.recoveryId,
            event.sourceFrameId,
        )
        require(value.size == 7 && value[6] == 1L) {
            "invalid Rust receiver recovery result record"
        }
        val kind = value[0].toInt()
        val binding = if (kind in BOUND_RESULT_KINDS) {
            MediaReceiverRecoveryBinding(
                decoderGeneration = value[2],
                streamEpoch = value[3],
                recoveryId = value[4],
                sourceFrameId = value[5],
            ).also { it.requireValid() }
        } else {
            require(value[2] == 0L && value[3] == 0L && value[4] == 0L && value[5] == 0L) {
                "Rust receiver recovery ignored result carried an identity"
            }
            null
        }
        return MediaReceiverRecoveryResult(kind, value[1].toInt(), binding)
    }

    private val BOUND_RESULT_KINDS = setOf(
        SC_MEDIA_RECEIVER_RESULT_PENDING,
        SC_MEDIA_RECEIVER_RESULT_ARMED,
        SC_MEDIA_RECEIVER_RESULT_BOUND,
        SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK,
        SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK,
    )

    private const val SC_MEDIA_RECEIVER_RESULT_PENDING = 3
    private const val SC_MEDIA_RECEIVER_RESULT_ARMED = 4
    private const val SC_MEDIA_RECEIVER_RESULT_BOUND = 5
    private const val SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK = 6
    private const val SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK = 7
}

internal data class MediaReceiverRecoveryEvent(
    val handle: Long,
    val type: Int,
    val keyframe: Boolean,
    val decoderGeneration: Long,
    val streamEpoch: Long,
    val recoveryId: Long,
    val sourceFrameId: Long,
)

internal data class MediaReceiverRecoveryBinding(
    val decoderGeneration: Long,
    val streamEpoch: Long,
    val recoveryId: Long,
    val sourceFrameId: Long,
) {
    fun requireValid() {
        require(decoderGeneration != 0L && streamEpoch != 0L && recoveryId != 0L && sourceFrameId != 0L)
    }

    fun asWireIdentity(): MediaRecoveryIdentity =
        MediaRecoveryIdentity(streamEpoch, recoveryId, sourceFrameId)
}

internal data class MediaReceiverRecoveryResult(
    val kind: Int,
    val reason: Int,
    val binding: MediaReceiverRecoveryBinding?,
)
