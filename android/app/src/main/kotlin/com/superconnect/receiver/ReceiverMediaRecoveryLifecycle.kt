package com.superconnect.receiver

/** Binds the Core receiver owner to one Activity decoder lifecycle. Callers serialize this object. */
internal class ReceiverMediaRecoveryLifecycle(
    private val progress: ReceiverProgressRuntime,
    private val sendRecoveryControl: (MediaRecoveryWireType, MediaRecoveryIdentity) -> Unit,
    private val replaceDecoder: () -> DecoderStart,
) : AutoCloseable {
    private var owner: ReceiverMediaRecoveryOwner? = null
    var callbacks: ReceiverDecoderRecoveryCallbacks? = null
        private set

    fun beginSession() {
        endSession()
        val generation = progress.currentGeneration()
        check(generation != 0L) { "receiver decoder generation did not begin" }
        val next = ReceiverMediaRecoveryOwner(generation)
        owner = next
        callbacks = ReceiverDecoderRecoveryCallbacks(
            progress = progress,
            recoveryOwner = next,
            decoderGeneration = progress::currentGeneration,
            sendRecoveryControl = sendRecoveryControl,
        )
    }

    fun onMarker(identity: MediaRecoveryIdentity): DecoderStart? {
        val callbacks = callbacks ?: return null
        val current = progress.currentGeneration()
        if (current == 0L || current == Long.MAX_VALUE) return null
        val result = callbacks.onRecoveryAnchor(identity, current + 1L) ?: return null
        return adoptTarget(result, current)
    }

    fun onFrame(frame: ReceivedVideoAccessUnit, generation: Long): ReceiverMediaRecoveryFrameDecision {
        val result = owner?.onFrame(frame, generation)
        val target = result?.binding?.decoderGeneration
        if (result == null || target == null ||
            (result.kind != RESULT_ARMED && result.kind != RESULT_BOUND)) {
            return ReceiverMediaRecoveryFrameDecision(result)
        }
        val current = progress.currentGeneration()
        if (target <= current) return ReceiverMediaRecoveryFrameDecision(result)
        if (current == Long.MAX_VALUE || target != current + 1L) {
            return ReceiverMediaRecoveryFrameDecision(result, DecoderStart.Failed)
        }
        check(progress.resetDecoderGeneration() == target) {
            "receiver progress generation did not follow recovery target"
        }
        return ReceiverMediaRecoveryFrameDecision(result, replaceDecoder())
    }

    /** Same-session video_config is decoder-only reconfiguration; preserve this binding's epoch/watermarks. */
    fun onDecoderReset(generation: Long) {
        owner?.onDecoderReset(generation)
    }

    fun attach(
        decoder: VideoDecoder,
        publishRecovery: () -> Unit,
        requestKeyframe: () -> Unit,
        publishPresented: () -> Unit,
        fatal: (VideoDecoder, String) -> Unit,
        isInstalled: () -> Boolean = { true },
    ) {
        checkNotNull(callbacks).attach(
            decoder, publishRecovery, requestKeyframe, publishPresented, fatal, isInstalled,
        )
    }

    fun endSession() {
        callbacks = null
        owner?.close()
        owner = null
    }

    override fun close() = endSession()

    private fun adoptTarget(result: MediaReceiverRecoveryResult, current: Long): DecoderStart? {
        if (result.kind != RESULT_ARMED && result.kind != RESULT_BOUND) return null
        val target = result.binding?.decoderGeneration ?: return null
        if (target <= current) return null
        if (target != current + 1L) return DecoderStart.Failed
        check(progress.resetDecoderGeneration() == target) {
            "receiver progress generation did not follow recovery target"
        }
        return replaceDecoder()
    }

    private companion object {
        const val RESULT_ARMED = 4
        const val RESULT_BOUND = 5
    }
}

internal data class ReceiverMediaRecoveryFrameDecision(
    val result: MediaReceiverRecoveryResult?,
    val decoderStart: DecoderStart? = null,
) {
    val boundBinding: MediaReceiverRecoveryBinding?
        get() {
            val value = result ?: return null
            return value.binding?.takeIf { value.kind == RESULT_BOUND }
        }

    private companion object {
        const val RESULT_BOUND = 5
    }
}
