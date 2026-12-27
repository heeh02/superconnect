package com.superconnect.receiver

/**
 * One owner per physical Surface. Only the encoder output worker writes these counters.
 * An empty dequeue proves that the worker returned, not that new Surface buffers arrived.
 */
internal class StandardSourceEncoderActivity {
    @Volatile private var polls = 0L
    @Volatile private var outputs = 0L
    @Volatile private var handedOff = false

    fun emptyPoll() { polls++ }
    fun output(accepted: Boolean) {
        handedOff = accepted
        outputs++
    }

    fun sample(generation: Long, media: StandardSourceMediaLedgerSnapshot): StandardSourceIdleSample? {
        if (!handedOff || outputs == 0L || !media.active || media.faulted ||
            !media.isConserved || media.reliableSubmitted == 0L || media.pending != 0L) return null
        return StandardSourceIdleSample(generation, polls, outputs, media)
    }
}

internal data class StandardSourceIdleSample(
    val generation: Long,
    val polls: Long,
    val outputs: Long,
    val media: StandardSourceMediaLedgerSnapshot,
) {
    fun quietSince(earlier: StandardSourceIdleSample): Boolean =
        generation == earlier.generation && polls > earlier.polls &&
            outputs == earlier.outputs && media == earlier.media
}

private fun StandardSourceRecoveryBinding.idleSample(): StandardSourceIdleSample? {
    if (detached || intentionalClose || !configured || reconfiguring ||
        sessionSnapshot.phase != StandardSourceSessionPhase.Streaming) return null
    val gate = encoderGate ?: return null
    val ledger = try { driver.mediaActivitySnapshot() }
    catch (_: IllegalStateException) { null }
    if (ledger == null) return null
    if (ledger.streamEpoch != streamEpoch || !gate.isActive()) return null
    return gate.activity.sample(gate.token, ledger)
}

/**
 * Armed after the first real submission. Surface input is producer-driven, so a still display
 * can legitimately go silent. Require a returning drain worker and an unchanged, drained ledger
 * through keyframe grace. TCP traffic alone is insufficient. A codec that silently discards
 * producer buffers cannot be distinguished here from a Surface with no new input.
 */
internal class StandardSourceMediaProgressWatchdog(
    private val executor: StandardSourceRecoveryExecutor,
    private val inactivityMs: Long,
    private val graceMs: Long,
    private val requestKeyframe: () -> Unit,
    private val fatal: (String) -> Unit,
) : AutoCloseable {
    private class Active(
        val binding: StandardSourceRecoveryBinding,
        val streamEpoch: Long,
        var task: StandardSourceRecoveryTask? = null,
        var ticket: Long = 0,
    )

    private var active: Active? = null

    init { require(inactivityMs > 0 && graceMs > 0) }

    fun start(binding: StandardSourceRecoveryBinding, streamEpoch: Long) {
        close()
        Active(binding, streamEpoch).also { active = it; arm(it) }
    }

    fun progress(bindingToken: Long, streamEpoch: Long) {
        val value = active ?: return
        if (value.binding.token != bindingToken || value.streamEpoch != streamEpoch) return
        arm(value)
    }

    fun stop(bindingToken: Long) {
        if (active?.binding?.token == bindingToken) close()
    }

    private fun arm(value: Active) {
        val ticket = ++value.ticket
        value.task?.cancel()
        value.task = executor.schedule(inactivityMs) {
            if (active !== value || ticket != value.ticket) return@schedule
            val before = value.binding.idleSample()
            requestKeyframe()
            if (active !== value || ticket != value.ticket) return@schedule
            value.task = executor.schedule(graceMs) grace@{
                if (active !== value || ticket != value.ticket) return@grace
                if (before != null && value.binding.idleSample()?.quietSince(before) == true) {
                    arm(value)
                } else {
                    active = null
                    fatal("encoder produced no media after keyframe grace")
                }
            }
        }
    }

    override fun close() {
        val previous = active ?: return
        previous.ticket++
        previous.task?.cancel()
        active = null
    }
}
