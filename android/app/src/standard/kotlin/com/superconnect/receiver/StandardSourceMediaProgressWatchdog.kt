package com.superconnect.receiver

/** Rolling encoder/AU liveness fence. TCP pongs cannot keep a frozen capture alive. */
internal class StandardSourceMediaProgressWatchdog(
    private val executor: StandardSourceRecoveryExecutor,
    private val inactivityMs: Long,
    private val graceMs: Long,
    private val requestKeyframe: () -> Unit,
    private val fatal: (String) -> Unit,
) : AutoCloseable {
    private data class Active(
        val bindingToken: Long,
        val streamEpoch: Long,
        var grace: Boolean = false,
        var task: StandardSourceRecoveryTask? = null,
    )

    private var active: Active? = null

    init { require(inactivityMs > 0 && graceMs > 0) }

    fun start(bindingToken: Long, streamEpoch: Long) {
        stop(bindingToken)
        Active(bindingToken, streamEpoch).also { active = it; arm(it, inactivityMs) }
    }

    fun progress(bindingToken: Long, streamEpoch: Long) {
        val value = active ?: return
        if (value.bindingToken != bindingToken || value.streamEpoch != streamEpoch) return
        value.grace = false
        arm(value, inactivityMs)
    }

    fun stop(bindingToken: Long) {
        active?.takeIf { it.bindingToken == bindingToken }?.let {
            it.task?.cancel()
            active = null
        }
    }

    private fun arm(value: Active, delayMs: Long) {
        value.task?.cancel()
        value.task = executor.schedule(delayMs) {
            if (active !== value) return@schedule
            if (!value.grace) {
                value.grace = true
                requestKeyframe()
                arm(value, graceMs)
            } else {
                active = null
                fatal("encoder produced no media after keyframe grace")
            }
        }
    }

    override fun close() {
        active?.task?.cancel()
        active = null
    }
}
