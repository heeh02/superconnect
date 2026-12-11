package com.superconnect.receiver

import android.os.Handler
import android.os.Looper

/** Activity-lifecycle executor for the session-scoped receiver progress publisher. */
internal class ReceiverProgressFeedbackController(
    private val progress: ReceiverProgressRuntime,
    sendReliableReplaceableControl: (sessionGeneration: Long, json: String) -> Boolean,
    private val awaitingKeyframe: () -> Boolean,
    private val handler: Handler = Handler(Looper.getMainLooper()),
) : AutoCloseable {
    private val publisher = ReceiverProgressFeedbackPublisher(sendReliableReplaceableControl)
    @Volatile private var sessionGeneration = 0L
    @Volatile private var closed = false
    private val tick = object : Runnable {
        override fun run() {
            val generation = sessionGeneration
            if (closed || generation <= 0L) return
            publishNow()
            handler.postDelayed(this, PUBLISH_INTERVAL_MS)
        }
    }

    fun beginSession(generation: Long): Boolean {
        if (closed || !publisher.begin(generation)) return false
        if (progress.beginSession() == 0L) {
            publisher.disconnect(generation)
            return false
        }
        sessionGeneration = generation
        handler.removeCallbacks(tick)
        handler.post(tick)
        return true
    }

    /** True only when this exact active session was ended. Stale disconnects have no effect. */
    fun endSession(generation: Long): Boolean {
        publisher.disconnect(generation)
        if (generation <= 0L || generation != sessionGeneration) return false
        sessionGeneration = 0L
        handler.removeCallbacks(tick)
        progress.endSession()
        return true
    }

    fun publishNow(): ReceiverProgressFeedbackResult {
        val generation = sessionGeneration
        val snapshot = progress.snapshot()
            ?: return ReceiverProgressFeedbackResult.Inactive
        return publisher.publish(
            sessionGeneration = generation,
            decoderGeneration = snapshot.generation,
            snapshot = snapshot,
            awaitingKeyframe = awaitingKeyframe(),
        )
    }

    override fun close() {
        if (closed) return
        closed = true
        sessionGeneration = 0L
        handler.removeCallbacks(tick)
        progress.close()
    }

    private companion object {
        const val PUBLISH_INTERVAL_MS = 1_000L
    }
}
