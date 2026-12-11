package com.superconnect.receiver

/** Production Receiver callback ordering against the Core-owned SCAPI-007 binding. */
fun main() {
    val sessionGate = ReceiverSessionGenerationGate()
    check(sessionGate.begin(11L))
    var oldDecoderRunning = true
    check(sessionGate.begin(12L) { oldDecoderRunning = false })
    check(!oldDecoderRunning) { "new session did not stop the old decoder" }
    check(!sessionGate.endIfCurrent(11L)) { "stale teardown closed a newer session" }
    check(sessionGate.endIfCurrent(12L))
    val freshProgress = ReceiverProgressRuntime()
    val oldProgressGeneration = freshProgress.beginSession()
    check(oldProgressGeneration > 0L && freshProgress.beginSession() == 0L)
    freshProgress.endSession()
    check(freshProgress.beginSession() > oldProgressGeneration)
    freshProgress.close()

    val progress = ReceiverProgressRuntime()
    progress.beginSession()
    var decoderGeneration = progress.currentGeneration()
    var replacementCount = 0
    val acknowledgements = mutableListOf<Pair<MediaRecoveryWireType, MediaRecoveryIdentity>>()
    val lifecycle = ReceiverMediaRecoveryLifecycle(
        progress = progress,
        sendRecoveryControl = { type, identity -> acknowledgements += type to identity },
        replaceDecoder = {
            decoderGeneration = progress.currentGeneration()
            replacementCount++
            DecoderStart.Started
        },
    )
    lifecycle.beginSession()
    val oldCallbacks = checkNotNull(lifecycle.callbacks)
    try {
        val identity = MediaRecoveryIdentity(
            generation = 0xfedc_ba98_7654_3210uL.toLong(),
            recoveryId = 0xffff_ffff_0000_0001uL.toLong(),
            sourceFrameId = 0x89ab_cdefuL.toLong(),
        )
        check(lifecycle.onMarker(identity) == null) { "marker before v2 frame rebuilt decoder" }
        val bound = lifecycle.onFrame(
            ReceivedVideoAccessUnit(ByteArray(0), true, identity.sourceFrameId, identity.generation),
            decoderGeneration,
        )
        check(bound.result?.kind == 5 && bound.decoderStart == DecoderStart.Started)
        check(decoderGeneration == progress.currentGeneration() && replacementCount == 1)
        progress.receiverComplete(progress.currentGeneration(), identity.sourceFrameId, true)
        check(progress.snapshot()?.generation == decoderGeneration)
        val firstBinding = checkNotNull(bound.boundBinding)
        check(lifecycle.onFrame(
            ReceivedVideoAccessUnit(ByteArray(0), true, identity.sourceFrameId, identity.generation),
            decoderGeneration,
        ).boundBinding == firstBinding) { "failed native submit consumed the full tuple" }
        val firstFact = DecoderFrameFact(decoderGeneration, identity.sourceFrameId, firstBinding)

        // The new tuple deliberately reuses sourceFrameId: a stale callback must still be fenced
        // by the captured recovery identity rather than mutable current owner state.
        val replacement = MediaRecoveryIdentity(identity.generation, identity.recoveryId + 1, identity.sourceFrameId)
        check(lifecycle.onMarker(replacement) == DecoderStart.Started) {
            "higher target decoder generation did not arm the replacement tuple"
        }
        check(replacementCount == 2)
        val replacementBound = lifecycle.onFrame(
            ReceivedVideoAccessUnit(ByteArray(0), true, replacement.sourceFrameId, replacement.generation),
            decoderGeneration,
        )
        check(replacementBound.result?.kind == 5 && replacementBound.decoderStart == null)
        val replacementBinding = checkNotNull(replacementBound.boundBinding)
        val pendingQueue = VideoFrameOwnershipQueue()
        check(pendingQueue.offer(
            ByteArray(1), true, replacement.sourceFrameId, 1, replacementBinding,
        ) == VideoFrameAdmission.Accepted)
        val failedPending = checkNotNull(pendingQueue.take())
        check(failedPending.recoveryBinding == replacementBinding)
        failedPending.release()
        lifecycle.callbacks?.onDecoderSubmit(firstFact)
        check(acknowledgements.isEmpty()) { "late old callback ACKed the newer bound tuple" }
        check(lifecycle.onFrame(
            ReceivedVideoAccessUnit(ByteArray(0), true, replacement.sourceFrameId, replacement.generation),
            decoderGeneration,
        ).boundBinding == replacementBinding) { "failed replacement submit consumed its tuple" }
        val replacementFact = DecoderFrameFact(decoderGeneration, replacement.sourceFrameId, replacementBinding)
        lifecycle.callbacks?.onDecoderSubmit(replacementFact)
        lifecycle.callbacks?.onDecoderSubmit(replacementFact)
        lifecycle.callbacks?.onDecoderOutput(replacementFact)
        lifecycle.callbacks?.onDecoderOutput(replacementFact)
        check(acknowledgements == listOf(
            MediaRecoveryWireType.Accepted to replacement,
            MediaRecoveryWireType.Output to replacement,
        )) { "ACK callbacks did not preserve the captured full tuple" }

        val resetGeneration = progress.resetDecoderGeneration()
        lifecycle.onDecoderReset(resetGeneration)
        lifecycle.callbacks?.onDecoderOutput(replacementFact)
        check(acknowledgements.size == 2) { "late callback ACKed after independent decoder reset" }
        check(lifecycle.onMarker(replacement) == null) {
            "completed tuple was re-armed after decoder-only reset"
        }
        check(lifecycle.onFrame(ReceivedVideoAccessUnit(ByteArray(0), false, 0L, 0L), resetGeneration).result == null) {
            "ordinary unmarked media entered enhanced correlation"
        }
        progress.endSession()
        progress.beginSession()
        decoderGeneration = progress.currentGeneration()
        lifecycle.beginSession()
        oldCallbacks.onDecoderOutput(replacementFact)
        check(acknowledgements.size == 2) { "old session callback crossed the new owner boundary" }
        val handoffIdentity = MediaRecoveryIdentity(
            identity.generation + 1, replacement.recoveryId + 1, replacement.sourceFrameId + 1,
        )
        check(lifecycle.onMarker(handoffIdentity) == null)
        val handoffBound = lifecycle.onFrame(
            ReceivedVideoAccessUnit(ByteArray(0), true, handoffIdentity.sourceFrameId, handoffIdentity.generation),
            decoderGeneration,
        )
        check(handoffBound.result?.kind == 5 && handoffBound.decoderStart == DecoderStart.Started) {
            "new owner did not receive a frame after peer handoff"
        }
        val newCallbacks = checkNotNull(lifecycle.callbacks)
        val handoffFact = DecoderFrameFact(
            decoderGeneration, handoffIdentity.sourceFrameId, checkNotNull(handoffBound.boundBinding),
        )
        lifecycle.close()
        newCallbacks.onDecoderOutput(handoffFact)
        check(acknowledgements.size == 2) { "callback into closed owner was not fenced" }
        println("ok: Android Receiver uses Core SCAPI-007 for pending, replacement and callback ACKs")
    } finally {
        lifecycle.close()
        progress.close()
    }
}
