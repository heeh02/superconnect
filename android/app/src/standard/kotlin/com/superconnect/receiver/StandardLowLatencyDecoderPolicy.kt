package com.superconnect.receiver

import android.media.MediaFormat

/** Standard decoder policy with an optional platform hint and shallow queue. */
internal class StandardLowLatencyDecoderPolicy(
    private val enabled: Boolean,
) : VideoDecoderPolicy {
    override val queueCapacity: Int = if (enabled) LOW_LATENCY_QUEUE_CAPACITY else BASELINE_QUEUE_CAPACITY

    override fun attemptCount(sdkInt: Int): Int =
        if (enabled && sdkInt >= MIN_LOW_LATENCY_API) 2 else 1

    override fun configureFormat(format: MediaFormat, sdkInt: Int, attempt: Int) {
        if (enabled && sdkInt >= MIN_LOW_LATENCY_API && attempt == 0) {
            format.setInteger(MediaFormat.KEY_LOW_LATENCY, 1)
        }
    }

    override fun describeAttempt(sdkInt: Int, attempt: Int): String =
        if (enabled && sdkInt >= MIN_LOW_LATENCY_API && attempt == 0) "standard-low-latency-hint" else "baseline"

    private companion object {
        const val MIN_LOW_LATENCY_API = 30
        const val BASELINE_QUEUE_CAPACITY = 4
        const val LOW_LATENCY_QUEUE_CAPACITY = 2
    }
}
