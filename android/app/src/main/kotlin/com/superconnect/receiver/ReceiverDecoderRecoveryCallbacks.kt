package com.superconnect.receiver

/** Registers decoder completion facts and recovery replies without owning the decoder lifecycle. */
internal class ReceiverDecoderRecoveryCallbacks(
    private val progress: ReceiverProgressRuntime,
    private val recoveryOwner: ReceiverMediaRecoveryOwner,
    private val decoderGeneration: () -> Long,
    private val sendRecoveryControl: (MediaRecoveryWireType, MediaRecoveryIdentity) -> Unit,
    private val log: (String) -> Unit = {},
) {
    fun onRecoveryAnchor(
        identity: MediaRecoveryIdentity,
        targetGeneration: Long = decoderGeneration(),
    ): MediaReceiverRecoveryResult? {
        if (targetGeneration == 0L) {
            log("ignoring recovery anchor without an active decoder generation")
            return null
        }
        val result = recoveryOwner.onMarker(identity, targetGeneration)
        if (result.kind == RESULT_IGNORED || result.kind == RESULT_REJECTED) {
            log("ignoring recovery anchor source=${identity.sourceFrameId} reason=${result.reason}")
        }
        return result
    }

    fun onDecoderSubmit(fact: DecoderFrameFact) {
        progress.decoderSubmit(fact.generation, fact.sourceFrameId)
        recoveryOwner.onDecoderSubmit(fact)?.takeIf { it.kind == RESULT_ACCEPTED_ACK }
            ?.binding?.asWireIdentity()?.let {
                sendRecoveryControl(MediaRecoveryWireType.Accepted, it)
        }
    }

    fun onDecoderOutput(fact: DecoderFrameFact) {
        progress.decoderOutput(fact.generation, fact.sourceFrameId)
        recoveryOwner.onDecoderOutput(fact)?.takeIf { it.kind == RESULT_OUTPUT_ACK }
            ?.binding?.asWireIdentity()?.let {
                sendRecoveryControl(MediaRecoveryWireType.Output, it)
        }
    }

    fun attach(
        decoder: VideoDecoder,
        publishRecovery: () -> Unit,
        requestKeyframe: () -> Unit,
        publishPresented: () -> Unit,
        fatal: (VideoDecoder, String) -> Unit,
        isInstalled: () -> Boolean = { true },
    ) {
        decoder.onNeedKeyframe = { generation ->
            if (isInstalled() && generation == decoderGeneration()) {
                progress.recoveryStarted(generation)
                publishRecovery()
                requestKeyframe()
            }
        }
        decoder.onDecoderSubmit = { fact -> if (isInstalled()) onDecoderSubmit(fact) }
        decoder.onDecoderOutput = { fact -> if (isInstalled()) onDecoderOutput(fact) }
        decoder.onRenderCalled = { fact ->
            if (isInstalled()) progress.renderCalled(fact.generation, fact.sourceFrameId)
        }
        decoder.onPresented = { fact ->
            if (isInstalled()) {
                progress.presented(fact.generation, fact.sourceFrameId)
                if (isInstalled() && fact.generation == decoderGeneration()) publishPresented()
            }
        }
        decoder.onFatalError = { fact ->
            if (isInstalled()) {
                progress.fatal(fact.generation, ReceiverProgressFatalReason.Decoder)
                if (isInstalled() && fact.generation == decoderGeneration()) fatal(decoder, fact.reason)
            }
        }
    }

    private companion object {
        const val RESULT_IGNORED = 1
        const val RESULT_REJECTED = 2
        const val RESULT_ACCEPTED_ACK = 6
        const val RESULT_OUTPUT_ACK = 7
    }
}
