package com.superconnect.receiver

/** Serial owner for progress, decoder and recovery binding across authorized peer handoffs. */
internal class ReceiverAuthorizedSessionLifecycle(
    private val generationGate: ReceiverSessionGenerationGate,
    private val progressFeedback: ReceiverProgressFeedbackController,
    private val recovery: ReceiverMediaRecoveryLifecycle,
    private val resetDecoder: () -> Long,
) {
    /** Caller holds the Activity lifecycle lock. */
    fun begin(generation: Long): Boolean {
        val previous = generationGate.currentGeneration()
        if (previous != 0L) {
            resetDecoder()
            recovery.endSession()
            progressFeedback.endSession(previous)
            generationGate.clear()
        }
        if (!progressFeedback.beginSession(generation)) return false
        generationGate.begin(generation)
        recovery.beginSession()
        return true
    }

    /** Caller holds the Activity lifecycle lock; stale generations return false without cleanup. */
    fun endIfCurrent(generation: Long): Boolean {
        if (!generationGate.endIfCurrent(generation)) return false
        resetDecoder()
        recovery.endSession()
        return true
    }

    /** Caller holds the Activity lifecycle lock. */
    fun close() {
        resetDecoder()
        generationGate.clear()
        recovery.endSession()
    }
}
