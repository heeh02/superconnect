package com.superconnect.receiver

fun runVideoSyncGateChecks() {
    val gate = VideoSyncGate()

    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Drop) {
        "a keyframe received before the decoder exists must not be consumed"
    }

    gate.onDecoderStarted()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "a fresh decoder must wait for a keyframe"
    }
    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Start) {
        "the first keyframe after decoder start must anchor playback"
    }
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Submit) {
        "P-frames must flow after the decoder is anchored"
    }

    gate.onDecoderStopped()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "frames must not be submitted while the surface decoder is gone"
    }
    gate.onDecoderStarted()
    check(gate.onFrame(isKeyframe = false) == VideoFrameAction.Drop) {
        "a recreated decoder must not consume stale P-frames"
    }
    check(gate.onFrame(isKeyframe = true) == VideoFrameAction.Start) {
        "a recreated decoder must be re-anchored by a new keyframe"
    }

    check(AndroidVideoCompatibility.advertisedCodecs() == listOf("h264")) {
        "generic Android must advertise the broadly decodable baseline codec"
    }
    check(AndroidVideoCompatibility.advertisedRefreshRate(120f) == 60f) {
        "Android receiver frame rate must not exceed its 60fps decoder timeline"
    }
    check(AndroidVideoCompatibility.suggestedMaxInputSize(1920, 1080) >= 3_000_000) {
        "1080p decoder input budget must fit a large inline-SPS/PPS IDR"
    }
    check(AndroidVideoCompatibility.suggestedMaxInputSize(100_000, 100_000) <= 16 * 1024 * 1024) {
        "decoder input budget must stay bounded for malformed dimensions"
    }
    runVideoFrameOwnershipQueueChecks()
    println("Android video sync: all lifecycle/compatibility checks passed")
}

private fun runVideoFrameOwnershipQueueChecks() {
    val queue = VideoFrameOwnershipQueue()
    val first = ByteArray(32) { 1 }
    val replacementKeyframe = ByteArray(32) { 2 }
    check(queue.offer(first, false, 1, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(replacementKeyframe, true, 2, 2) == VideoFrameAdmission.Accepted)
    check(first.all { it == 0.toByte() } && replacementKeyframe.any { it != 0.toByte() }) {
        "keyframe replacement did not release only the superseded decoder owner"
    }
    val normal = checkNotNull(queue.take())
    check(normal.data === replacementKeyframe)
    normal.release()
    check(replacementKeyframe.all { it == 0.toByte() }) {
        "normal MediaCodec submission did not release its accepted owner"
    }

    val queuedOne = ByteArray(32) { 3 }
    val queuedTwo = ByteArray(32) { 4 }
    val rejected = ByteArray(32) { 5 }
    check(queue.offer(queuedOne, false, 3, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(queuedTwo, false, 4, 2) == VideoFrameAdmission.Accepted)
    check(queue.offer(rejected, false, 5, 2) == VideoFrameAdmission.Backpressured)
    check(queuedOne.all { it == 0.toByte() } && queuedTwo.all { it == 0.toByte() } &&
        rejected.any { it != 0.toByte() } && queue.isAwaitingKeyframe) {
        "backpressure did not release queued owners while preserving caller ownership of rejection"
    }
    rejected.fill(0)

    val staleDelta = ByteArray(32) { 6 }
    check(queue.offer(staleDelta, false, 6, 2) == VideoFrameAdmission.Rejected &&
        staleDelta.any { it != 0.toByte() }) {
        "resync rejection consumed a payload that still belongs to the caller"
    }
    staleDelta.fill(0)

    val stopOwned = ByteArray(32) { 7 }
    check(queue.offer(stopOwned, true, 7, 2) == VideoFrameAdmission.Accepted &&
        !queue.isAwaitingKeyframe)
    queue.releaseAll()
    check(stopOwned.all { it == 0.toByte() } && queue.isEmpty) {
        "decoder stop/error cleanup retained an accepted payload"
    }
}
