package com.superconnect.receiver

internal enum class DecoderStart { Deferred, Started, Failed }

/**
 * Keeps a MediaCodec instance from receiving P-frames until that exact instance has consumed an IDR.
 * A SurfaceView can be created or replaced after video_config, so an earlier keyframe must never count
 * as synchronization for a decoder that did not exist yet.
 */
enum class VideoFrameAction { Drop, Start, Submit }

/** One exact VIDEO payload owned by the decoder queue until MediaCodec submission or release. */
internal class OwnedDecoderFrame(
    val data: ByteArray,
    val isKeyframe: Boolean,
    val sourceFrameId: Long,
    val recoveryBinding: MediaReceiverRecoveryBinding?,
) {
    fun release() { data.fill(0) }
}

internal enum class VideoFrameAdmission { Accepted, Rejected, Backpressured }

/** Host-testable ownership core for VideoDecoder's bounded dependency-aware input queue. */
internal class VideoFrameOwnershipQueue(private val byteLimit: Int = 16 * 1024 * 1024) {
    init { require(byteLimit > 0) }
    private var queuedBytes = 0
    private val frames = ArrayDeque<OwnedDecoderFrame>()
    @Volatile private var awaitingKeyframe = false

    val isAwaitingKeyframe: Boolean get() = awaitingKeyframe
    val isEmpty: Boolean get() = frames.isEmpty()

    fun offer(
        data: ByteArray,
        isKeyframe: Boolean,
        sourceFrameId: Long,
        capacity: Int,
        recoveryBinding: MediaReceiverRecoveryBinding? = null,
    ): VideoFrameAdmission {
        require(capacity > 0)
        if (isKeyframe) {
            releaseAll()
            awaitingKeyframe = false
        }
        if (awaitingKeyframe) return VideoFrameAdmission.Rejected
        if (frames.size >= capacity || data.size > byteLimit - queuedBytes) {
            releaseAll()
            awaitingKeyframe = true
            return VideoFrameAdmission.Backpressured
        }
        frames.addLast(OwnedDecoderFrame(data, isKeyframe, sourceFrameId, recoveryBinding))
        queuedBytes += data.size
        return VideoFrameAdmission.Accepted
    }

    fun take(): OwnedDecoderFrame? =
        frames.removeFirstOrNull()?.also { queuedBytes -= it.data.size }

    fun releaseAll() {
        while (frames.isNotEmpty()) frames.removeFirst().release()
        queuedBytes = 0
    }
}

class VideoSyncGate {
    private var decoderReady = false
    @Volatile private var awaitingKeyframe = true

    val isAwaitingKeyframe: Boolean get() = awaitingKeyframe

    fun onDecoderStarted() {
        decoderReady = true
        awaitingKeyframe = true
    }

    fun onDecoderStopped() {
        decoderReady = false
        awaitingKeyframe = true
    }

    fun onFrame(isKeyframe: Boolean): VideoFrameAction {
        if (!decoderReady) return VideoFrameAction.Drop
        if (awaitingKeyframe) {
            if (!isKeyframe) return VideoFrameAction.Drop
            awaitingKeyframe = false
            return VideoFrameAction.Start
        }
        return VideoFrameAction.Submit
    }
}
