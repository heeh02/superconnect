package com.superconnect.receiver

private class TestClock {
    private var value = 100L
    fun now(): Long = ++value
}

fun main() {
    val clock = TestClock()
    ReceiverProgressRuntime(clock::now).use { progress ->
        val phaseChanges = mutableListOf<ReceiverProgressPhase>()
        progress.onPhaseChanged = { phaseChanges += it.phase }
        val firstGeneration = progress.beginSession()
        val connected = progress.snapshot() ?: error("active session omitted progress")
        check(firstGeneration > 0 && connected.stageCounts.contentEquals(LongArray(5)))
        check(connected.presentedCount == 0L)

        progress.receiverComplete(firstGeneration, 40, anchor = true)
        progress.decoderSubmit(firstGeneration, 40)
        progress.decoderOutput(firstGeneration, 40)
        check(progress.snapshot()?.phase == ReceiverProgressPhase.Active)
        progress.renderCalled(firstGeneration, 40)
        val released = progress.snapshot() ?: error("missing render-call snapshot")
        check(released.renderCalledCount == 1L && released.presentedCount == 0L) {
            "render call was falsely promoted to Presented"
        }
        check(released.bottleneck == ReceiverProgressBottleneck.Presented)

        progress.fatal(firstGeneration, ReceiverProgressFatalReason.Decoder)
        check(progress.snapshot()?.phase == ReceiverProgressPhase.Fatal)
        val secondGeneration = progress.resetDecoderGeneration()
        check(secondGeneration > firstGeneration)
        progress.decoderOutput(firstGeneration, 40)
        check(progress.snapshot()?.decoderOutputCount == 1L) { "stale decoder callback advanced state" }

        progress.receiverComplete(secondGeneration, 41, anchor = true)
        progress.decoderSubmit(secondGeneration, 41)
        progress.decoderOutput(secondGeneration, 41)
        progress.renderCalled(secondGeneration, 41)
        check(progress.snapshot()?.presentedCount == 0L)
        progress.presented(secondGeneration, 41)
        val proven = progress.snapshot() ?: error("missing presented snapshot")
        check(proven.presentedCount == 1L && proven.inFlightFrames == 0)
        check(phaseChanges.containsAll(listOf(
            ReceiverProgressPhase.AwaitingAnchor,
            ReceiverProgressPhase.Active,
            ReceiverProgressPhase.Fatal,
        )))

        progress.endSession()
        check(progress.snapshot() == null)
        check(progress.currentGeneration() == 0L)
        val next = progress.beginSession()
        check(next > secondGeneration)
        progress.decoderOutput(secondGeneration, 41)
        progress.presented(secondGeneration, 41)
        check(progress.snapshot()?.stageCounts?.all { it == 0L } == true)
        progress.close()
        // A codec worker releases its native resources independently of Activity destruction.
        // Completion facts arriving after close must neither enter a freed handle nor reopen it.
        progress.decoderSubmit(next, 1)
        progress.decoderOutput(next, 1)
        progress.renderCalled(next, 1)
        progress.presented(next, 1)
        progress.fatal(next, ReceiverProgressFatalReason.Decoder)
        check(progress.currentGeneration() == 0L && progress.snapshot() == null)
    }
    runRecoveryKeyframeAnchorCheck()
    val config = CanonicalVideoConfig(2560, 1600, 120, lowLatency = true)
    val wire = VideoConfigWireNative.encode(config) ?: error("video config encode failed")
    check(String(wire) == "{\"type\":\"video_config\",\"codec\":\"h264\",\"width\":2560,\"height\":1600,\"hdr\":\"off\",\"lowLatency\":true,\"refreshRate\":120}")
    check(VideoConfigWireNative.decode(wire) == config)
    check(VideoConfigWireNative.decode("{\"type\":\"video_config\",\"codec\":\"hevc\",\"width\":1,\"height\":1}".toByteArray()) == null)
    println("Android active Rust receiver progress: stage/fatal/reset/presentation vectors passed")
}

private fun runRecoveryKeyframeAnchorCheck() {
    val clock = TestClock()
    ReceiverProgressRuntime(clock::now).use { progress ->
        val generation = progress.beginSession()
        progress.receiverComplete(generation, 1, anchor = true)
        progress.decoderSubmit(generation, 1)
        progress.decoderOutput(generation, 1)
        check(progress.snapshot()?.phase == ReceiverProgressPhase.Active)

        progress.recoveryStarted(generation)
        check(progress.snapshot()?.phase == ReceiverProgressPhase.Recovering)

        // A normal request_keyframe response carries only an IDR. It is still an observed
        // keyframe anchor fact; enhanced recovery ACK correlation is a separate concern.
        progress.receiverComplete(generation, 4, anchor = true)
        progress.decoderSubmit(generation, 4)
        progress.decoderOutput(generation, 4)
        val recovered = progress.snapshot() ?: error("missing recovered progress snapshot")
        check(recovered.phase == ReceiverProgressPhase.Active) {
            "a recovered keyframe did not reactivate receiver progress"
        }
        check(recovered.decoderOutputCount == 2L) {
            "decoder output after recovery was not tracked"
        }
    }
}
