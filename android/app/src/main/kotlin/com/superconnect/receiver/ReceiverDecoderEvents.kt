package com.superconnect.receiver

/** A decoder may finish after a handoff. Both the presentation peer and the authorized Session
 * are captured once. Never look up "whichever peer is active" to deliver an old completion. */
internal class ReceiverDecoderEvents(
    private val peerId: Long,
    private val sessionGeneration: Long,
    private val current: () -> Boolean,
    private val dispatch: (() -> Unit) -> Unit,
    private val send: (Long) -> Unit,
    private val publish: (ReceiverPresentationFact) -> Unit,
) {
    @Volatile private var live = true
    fun close() { live = false }

    fun requestKeyframe() {
        // Session.onBytes owns its own lock before entering the Activity lifecycle lock.
        // A renderer or a Surface retry must never acquire the same locks in reverse order.
        dispatch { if (live && current()) send(sessionGeneration) }
    }

    fun configured(width: Int, height: Int) =
        emit(ReceiverPresentationFact.mediaConfigured(peerId, width, height))

    fun presented() = emit(ReceiverPresentationFact.mediaAnchorPresented(peerId))

    fun backlog() = emit(ReceiverPresentationFact.mediaRecoveryStarted(
        peerId, ReceiverPresentationReason.DecoderBacklog,
    ))

    fun completed(result: DecoderStart?, recovering: Boolean = false) {
        when (result) {
            DecoderStart.Started -> {
                if (recovering) emit(ReceiverPresentationFact.mediaRecoveryStarted(
                    peerId, ReceiverPresentationReason.DecoderFatal,
                ))
                requestKeyframe()
            }
            DecoderStart.Failed -> emit(ReceiverPresentationFact.mediaFailed(
                peerId, ReceiverPresentationReason.DecoderRebuildFailed,
            ))
            else -> Unit
        }
    }

    private fun emit(fact: ReceiverPresentationFact) {
        if (live && current()) publish(fact)
    }
}
