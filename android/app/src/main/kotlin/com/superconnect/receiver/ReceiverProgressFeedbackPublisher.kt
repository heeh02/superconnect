package com.superconnect.receiver

internal enum class ReceiverProgressFeedbackResult {
    Sent,
    Inactive,
    StaleGeneration,
    InvalidSnapshot,
    Throttled,
    FatalReset,
    SendFailed,
}

/**
 * Session-scoped serializer for the shared `receiver_progress` CONTROL schema v1.
 *
 * The publisher owns no media state. Its sender only admits one reliable, replaceable diagnostic
 * record to the active peer; rejection drops this sample and cannot block video or reliable input.
 */
internal class ReceiverProgressFeedbackPublisher(
    private val sendReliableReplaceableControl: (sessionGeneration: Long, json: String) -> Boolean,
    private val nowMs: () -> Long = { System.nanoTime() / 1_000_000L },
) {
    private data class Publication(val sessionGeneration: Long, val json: String)
    private sealed interface Preparation {
        data class Ready(val publication: Publication) : Preparation
        data class Rejected(val result: ReceiverProgressFeedbackResult) : Preparation
    }

    private val lock = Any()
    private var sessionGeneration = 0L
    private var decoderGeneration = 0L
    private var rejectedDecoderGeneration = 0L
    private var lastAttemptAtMs = 0L

    fun begin(generation: Long): Boolean = synchronized(lock) {
        if (generation <= 0 || generation > UINT32_MAX) return@synchronized false
        if (sessionGeneration != 0L && generation <= sessionGeneration) return@synchronized false
        sessionGeneration = generation
        decoderGeneration = 0L
        rejectedDecoderGeneration = 0L
        lastAttemptAtMs = 0L
        true
    }

    fun disconnect(generation: Long) = synchronized(lock) {
        if (generation <= 0 || generation != sessionGeneration) return@synchronized
        sessionGeneration = 0L
        decoderGeneration = 0L
        rejectedDecoderGeneration = 0L
        lastAttemptAtMs = 0L
    }

    fun isActive(): Boolean = synchronized(lock) { sessionGeneration != 0L }

    fun publish(
        sessionGeneration: Long,
        decoderGeneration: Long,
        snapshot: ReceiverProgressSnapshot,
        awaitingKeyframe: Boolean,
    ): ReceiverProgressFeedbackResult {
        val publication = synchronized(lock) {
            prepareLocked(sessionGeneration, decoderGeneration, snapshot, awaitingKeyframe)
        }
        if (publication is Preparation.Rejected) return publication.result
        publication as Preparation.Ready
        return if (sendReliableReplaceableControl(
                publication.publication.sessionGeneration, publication.publication.json)) {
            ReceiverProgressFeedbackResult.Sent
        } else {
            ReceiverProgressFeedbackResult.SendFailed
        }
    }

    private fun prepareLocked(
        requestedSessionGeneration: Long,
        requestedDecoderGeneration: Long,
        snapshot: ReceiverProgressSnapshot,
        awaitingKeyframe: Boolean,
    ): Preparation {
        if (sessionGeneration == 0L) return rejected(ReceiverProgressFeedbackResult.Inactive)
        if (requestedSessionGeneration <= 0 || requestedSessionGeneration != sessionGeneration) {
            return rejected(ReceiverProgressFeedbackResult.StaleGeneration)
        }
        if (!validSnapshot(requestedDecoderGeneration, snapshot)) {
            return rejected(ReceiverProgressFeedbackResult.InvalidSnapshot)
        }
        if ((decoderGeneration != 0L && requestedDecoderGeneration < decoderGeneration) ||
            requestedDecoderGeneration <= rejectedDecoderGeneration) {
            return rejected(ReceiverProgressFeedbackResult.StaleGeneration)
        }
        if (snapshot.phase == ReceiverProgressPhase.Fatal) {
            rejectedDecoderGeneration = requestedDecoderGeneration
            decoderGeneration = 0L
            lastAttemptAtMs = 0L
            return rejected(ReceiverProgressFeedbackResult.FatalReset)
        }
        if (snapshot.phase != ReceiverProgressPhase.AwaitingAnchor &&
            snapshot.phase != ReceiverProgressPhase.Active &&
            snapshot.phase != ReceiverProgressPhase.Recovering) {
            return rejected(ReceiverProgressFeedbackResult.InvalidSnapshot)
        }
        if (decoderGeneration != requestedDecoderGeneration) {
            decoderGeneration = requestedDecoderGeneration
            lastAttemptAtMs = 0L
        }
        val now = try { nowMs() } catch (_: Exception) { 0L }
        if (now <= 0 || (lastAttemptAtMs != 0L && now < lastAttemptAtMs)) {
            return rejected(ReceiverProgressFeedbackResult.InvalidSnapshot)
        }
        if (lastAttemptAtMs != 0L && now - lastAttemptAtMs < PUBLISH_INTERVAL_MS) {
            return rejected(ReceiverProgressFeedbackResult.Throttled)
        }
        // Reserve before the socket admission call so a rejected sample cannot create a retry storm.
        lastAttemptAtMs = now
        val encoded = encode(
            sessionGeneration, requestedDecoderGeneration, snapshot, awaitingKeyframe,
        ) ?: return rejected(ReceiverProgressFeedbackResult.InvalidSnapshot)
        return Preparation.Ready(Publication(sessionGeneration, encoded))
    }

    private fun rejected(result: ReceiverProgressFeedbackResult): Preparation =
        Preparation.Rejected(result)

    private fun validSnapshot(
        requestedDecoderGeneration: Long,
        snapshot: ReceiverProgressSnapshot,
    ): Boolean {
        if (!exactJsonInteger(requestedDecoderGeneration) || requestedDecoderGeneration == 0L ||
            snapshot.generation != requestedDecoderGeneration || snapshot.stageCounts.size < 4 ||
            snapshot.latestSourceFrameIds.size < 4) return false
        for (index in 0 until 4) {
            if (!exactJsonInteger(snapshot.stageCounts[index]) ||
                snapshot.latestSourceFrameIds[index] !in 0L..UINT32_MAX) return false
        }
        return true
    }

    private fun encode(
        sessionGeneration: Long,
        decoderGeneration: Long,
        snapshot: ReceiverProgressSnapshot,
        awaitingKeyframe: Boolean,
    ): String? = ReceiverProgressNative.nativeEncodeWire(longArrayOf(
        sessionGeneration, decoderGeneration,
        snapshot.stageCounts[0], snapshot.stageCounts[1],
        snapshot.stageCounts[2], snapshot.stageCounts[3],
        snapshot.latestSourceFrameIds[0], snapshot.latestSourceFrameIds[1],
        snapshot.latestSourceFrameIds[2], snapshot.latestSourceFrameIds[3],
        if (awaitingKeyframe) 1 else 0,
    ))?.toString(Charsets.UTF_8)

    private fun exactJsonInteger(value: Long): Boolean = value in 0L..MAX_EXACT_JSON_INTEGER

    private companion object {
        const val PUBLISH_INTERVAL_MS = 1_000L
        const val UINT32_MAX = 4_294_967_295L
        const val MAX_EXACT_JSON_INTEGER = 9_007_199_254_740_991L
    }
}
