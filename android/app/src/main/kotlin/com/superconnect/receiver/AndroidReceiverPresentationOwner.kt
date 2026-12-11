package com.superconnect.receiver

/**
 * Composition owner for the one opaque Rust presentation runtime. Driver callbacks publish typed
 * facts here; this adapter only serializes fact revisions and forwards Rust snapshots to the UI.
 */
internal class AndroidReceiverPresentationOwner(
    inputReturnSupported: Boolean,
    private val activeGeneration: () -> Long,
    private val publishSnapshot: (ReceiverPresentationSnapshot) -> Unit,
    private val logFailure: (RuntimeException) -> Unit,
) : AutoCloseable {
    private val runtime = ReceiverPresentationRuntime(inputReturnSupported)
    private val revisionLock = Any()
    private var progressGeneration = 0L
    private var progressRevision = 0L
    @Volatile private var observedInputState = InputOwnershipState.Local
    @Volatile private var observedInputFailed = false

    init { runtime.onSnapshot = publishSnapshot }

    fun snapshot(): ReceiverPresentationSnapshot = runtime.snapshot()

    fun generation(): Long = activeGeneration().coerceAtLeast(0L)

    fun apply(fact: ReceiverPresentationFact) {
        try {
            runtime.apply(fact)
        } catch (error: RuntimeException) {
            logFailure(error)
        }
    }

    fun publishProgress(progress: ReceiverProgressSnapshot) {
        val generation = generation()
        if (generation <= 0) return
        val revision = synchronized(revisionLock) {
            if (progressGeneration != generation) {
                progressGeneration = generation
                progressRevision = 0
            }
            check(progressRevision < Long.MAX_VALUE) {
                "receiver presentation progress revision exhausted"
            }
            progressRevision += 1
            progressRevision
        }
        apply(ReceiverPresentationFact.mediaProgress(generation, progress, revision))
        if (progress.phase == ReceiverProgressPhase.Active) {
            apply(ReceiverPresentationFact.mediaAnchorDecoded(generation))
            if (observedInputFailed) publishInputFailure() else publishInput(observedInputState)
        }
    }

    fun publishInput(state: InputOwnershipState) {
        observedInputState = state
        if (state == InputOwnershipState.Arming || state == InputOwnershipState.Remote) {
            observedInputFailed = false
        }
        withGeneration { generation ->
        apply(when (state) {
            InputOwnershipState.Local -> ReceiverPresentationFact.inputLocal(generation)
            InputOwnershipState.Arming -> ReceiverPresentationFact.inputArming(generation)
            InputOwnershipState.Remote -> ReceiverPresentationFact.inputRemote(generation)
            InputOwnershipState.Releasing -> ReceiverPresentationFact.inputReleasing(generation)
        })
        }
    }

    fun publishInputFailure() {
        observedInputFailed = true
        withGeneration { apply(ReceiverPresentationFact.inputFailed(it)) }
    }

    fun publishMediaConfigured(width: Int, height: Int) = withGeneration {
        apply(ReceiverPresentationFact.mediaConfigured(it, width, height))
    }

    fun publishMediaRecovery(reason: ReceiverPresentationReason) = withGeneration {
        apply(ReceiverPresentationFact.mediaRecoveryStarted(it, reason))
    }

    fun publishMediaFailure(reason: ReceiverPresentationReason) = withGeneration {
        apply(ReceiverPresentationFact.mediaFailed(it, reason))
    }

    fun publishAnchorPresented() = withGeneration {
        apply(ReceiverPresentationFact.mediaAnchorPresented(it))
    }

    private inline fun withGeneration(action: (Long) -> Unit) {
        val generation = generation()
        if (generation > 0) action(generation)
    }

    override fun close() = runtime.close()
}
