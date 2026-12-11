package com.superconnect.receiver

fun main() {
    ReceiverPresentationRuntime().use { runtime ->
        check(runtime.snapshot().phase == ReceiverPresentationPhase.Idle)
        check(runtime.apply(ReceiverPresentationFact.listenerStarting()).accepted)
        check(runtime.apply(ReceiverPresentationFact.listenerListening()).snapshot.listenerReady)
        check(runtime.apply(ReceiverPresentationFact.admissionAccepted(17)).snapshot.phase ==
            ReceiverPresentationPhase.Authenticating)
        check(runtime.apply(ReceiverPresentationFact.admissionAuthenticated(17)).accepted)
        check(runtime.apply(ReceiverPresentationFact.capabilityCommitted(
            17, ReceiverProjection.Mirror)).snapshot.projection == ReceiverProjection.Mirror)
        check(runtime.apply(ReceiverPresentationFact.sessionReady(17)).accepted)
        check(runtime.apply(ReceiverPresentationFact.mediaConfigured(17, 2880, 1920)).snapshot.phase ==
            ReceiverPresentationPhase.AwaitingAnchor)
        val progress = ReceiverProgressSnapshot(
            ReceiverProgressPhase.Active, 0, ReceiverProgressBottleneck.None, 1, 0, 1, 0,
            longArrayOf(1, 1, 1, 1, 1), LongArray(5), LongArray(4), LongArray(4),
            LongArray(9), 0, 0, 0, 0, 0)
        val streaming = runtime.apply(ReceiverPresentationFact.mediaProgress(17, progress, 1)).snapshot
        check(streaming.phase == ReceiverPresentationPhase.Streaming)
        check(runtime.apply(ReceiverPresentationFact.inputRemote(17)).snapshot.control ==
            ReceiverPresentationControl.Remote)
        val stale = runtime.apply(ReceiverPresentationFact.sessionFailed(16))
        check(!stale.accepted && stale.rejection == 2)
        check(receiverPresentationCopy(streaming).headline.contains("投屏"))
    }
    var generation = 31L
    AndroidReceiverPresentationOwner(true, { generation }, {}, { throw it }).use { owner ->
        owner.apply(ReceiverPresentationFact.listenerListening())
        owner.apply(ReceiverPresentationFact.admissionAccepted(generation))
        owner.apply(ReceiverPresentationFact.admissionAuthenticated(generation))
        owner.apply(ReceiverPresentationFact.capabilityCommitted(generation, ReceiverProjection.Extend))
        owner.apply(ReceiverPresentationFact.sessionReady(generation))
        owner.publishInput(InputOwnershipState.Remote)
        check(owner.snapshot().control == ReceiverPresentationControl.Unavailable)
        owner.publishMediaConfigured(1920, 1080)
        owner.publishProgress(activeProgress())
        check(owner.snapshot().control == ReceiverPresentationControl.Remote)
    }
    println("PASS: Android JNI receiver presentation single-owner runtime")
}

private fun activeProgress() = ReceiverProgressSnapshot(
    ReceiverProgressPhase.Active, 0, ReceiverProgressBottleneck.None, 1, 0, 1, 0,
    longArrayOf(1, 1, 1, 1, 1), LongArray(5), LongArray(4), LongArray(4),
    LongArray(9), 0, 0, 0, 0, 0)
