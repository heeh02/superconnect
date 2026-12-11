package com.superconnect.receiver

private class FeedbackClock {
    var value = 1_000L
    fun now(): Long = value
}

fun main() {
    val clock = FeedbackClock()
    val sent = mutableListOf<Pair<Long, String>>()
    var admit = true
    val publisher = ReceiverProgressFeedbackPublisher(
        sendReliableReplaceableControl = { generation, json ->
            if (admit) sent += generation to json
            admit
        },
        nowMs = clock::now,
    )
    check(publisher.begin(7))
    val snapshot = feedbackSnapshot(generation = 11)
    check(publisher.publish(7, 11, snapshot, awaitingKeyframe = false) ==
        ReceiverProgressFeedbackResult.Sent)
    check(sent.single() == 7L to
        "{\"type\":\"receiver_progress\",\"schemaVersion\":1," +
        "\"sessionGeneration\":7,\"decoderGeneration\":11," +
        "\"receiverComplete\":5,\"decoderSubmitted\":4,\"decoderOutput\":3," +
        "\"renderCalled\":2,\"lastReceiverCompleteFrameId\":105," +
        "\"lastDecoderSubmittedFrameId\":104,\"lastDecoderOutputFrameId\":103," +
        "\"lastRenderCalledFrameId\":102,\"awaitingKeyframe\":false}")
    val canonical = sent.single().second.toByteArray(Charsets.UTF_8)
    val decoded = checkNotNull(ReceiverProgressNative.nativeDecodeWire(canonical))
    check(decoded.contentEquals(longArrayOf(7, 11, 5, 4, 3, 2, 105, 104, 103, 102, 0)))
    check(checkNotNull(ReceiverProgressNative.nativeEncodeWire(decoded)).contentEquals(canonical))
    for (invalid in listOf(
        sent.single().second.replace("\"schemaVersion\":1", "\"schemaVersion\":2"),
        sent.single().second.replace("\"schemaVersion\":1", "\"schemaVersion\":1,\"schemaVersion\":1"),
        sent.single().second.replace("\"schemaVersion\":1", "\"schemaVersion\":1,\"extra\":0"),
        sent.single().second.replace("\"awaitingKeyframe\":false", "\"awaitingKeyframe\":\"false\""),
    )) check(ReceiverProgressNative.nativeDecodeWire(invalid.toByteArray()) == null)
    check(ReceiverProgressNative.nativeDecodeWire(ByteArray(1_025) { 'x'.code.toByte() }) == null)
    check(ReceiverProgressNative.nativeEncodeWire(decoded.copyOf().also { it[0] = 0 }) == null)
    check(ReceiverProgressNative.nativeEncodeWire(decoded.copyOf().also { it[1] = 9_007_199_254_740_992L }) == null)
    val keyframe = checkNotNull(ReceiverProgressNative.nativeEncodeKeyframeRequest(0))
    check(String(keyframe) == "{\"type\":\"request_keyframe\"}")
    check(ReceiverProgressNative.nativeDecodeKeyframeRequest(keyframe) == 0)
    check(ReceiverProgressNative.nativeDecodeKeyframeRequest(
        "{\"type\":\"request_keyframe\",\"reason\":\"udp_gap\"}".toByteArray()) == 1)
    check(ReceiverProgressNative.nativeDecodeKeyframeRequest(
        "{\"type\":\"request_keyframe\",\"reason\":\"other\"}".toByteArray()) == -1)

    clock.value += 999
    check(publisher.publish(7, 11, snapshot, false) == ReceiverProgressFeedbackResult.Throttled)
    clock.value += 1
    check(publisher.publish(6, 11, snapshot, false) == ReceiverProgressFeedbackResult.StaleGeneration)
    check(publisher.publish(7, 10, snapshot.copy(generation = 10), false) ==
        ReceiverProgressFeedbackResult.StaleGeneration)

    val inexact = snapshot.copy(stageCounts = snapshot.stageCounts.copyOf().also {
        it[0] = 9_007_199_254_740_992L
    })
    check(publisher.publish(7, 11, inexact, false) ==
        ReceiverProgressFeedbackResult.InvalidSnapshot)
    val oversizedFrameId = snapshot.copy(latestSourceFrameIds = snapshot.latestSourceFrameIds.copyOf().also {
        it[0] = 4_294_967_296L
    })
    check(publisher.publish(7, 11, oversizedFrameId, false) ==
        ReceiverProgressFeedbackResult.InvalidSnapshot)

    val fatal = snapshot.copy(phase = ReceiverProgressPhase.Fatal)
    check(publisher.publish(7, 11, fatal, true) == ReceiverProgressFeedbackResult.FatalReset)
    clock.value += 1_000
    check(publisher.publish(7, 11, snapshot, false) == ReceiverProgressFeedbackResult.StaleGeneration)
    check(publisher.publish(7, 12, snapshot.copy(generation = 12), true) ==
        ReceiverProgressFeedbackResult.Sent)

    clock.value += 1_000
    admit = false
    check(publisher.publish(7, 12, snapshot.copy(generation = 12), true) ==
        ReceiverProgressFeedbackResult.SendFailed)
    admit = true
    clock.value += 1_000
    check(publisher.publish(7, 12, snapshot.copy(generation = 12), true) ==
        ReceiverProgressFeedbackResult.Sent) { "a telemetry admission failure poisoned the session" }

    publisher.disconnect(6)
    check(publisher.isActive()) { "stale disconnect reset the active owner" }
    publisher.disconnect(7)
    check(!publisher.isActive())
    check(publisher.publish(7, 12, snapshot.copy(generation = 12), false) ==
        ReceiverProgressFeedbackResult.Inactive)
    check(!publisher.begin(4_294_967_296L)) { "schema UInt32 session generation was widened" }
    println("Android receiver progress feedback: canonical wire/schema/session/fatal/failure vectors passed")
}

private fun feedbackSnapshot(generation: Long) = ReceiverProgressSnapshot(
    phase = ReceiverProgressPhase.Active,
    fatalReason = 0,
    bottleneck = ReceiverProgressBottleneck.Presented,
    trackedFrames = 4,
    inFlightFrames = 1,
    generation = generation,
    phaseAgeUs = 10,
    stageCounts = longArrayOf(5, 4, 3, 2, 1),
    latestSourceFrameIds = longArrayOf(105, 104, 103, 102, 101),
    lastStageLatencyUs = longArrayOf(1, 2, 3, 4),
    maxStageLatencyUs = longArrayOf(2, 3, 4, 5),
    ignoredCounts = LongArray(9),
    bottleneckSourceFrameId = 105,
    bottleneckAgeUs = 5,
    resetCount = 0,
    recoveryCount = 0,
    fatalCount = 0,
)
