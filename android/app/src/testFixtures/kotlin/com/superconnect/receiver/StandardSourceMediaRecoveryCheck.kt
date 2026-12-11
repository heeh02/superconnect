package com.superconnect.receiver

import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicInteger

/** Production-shaped Android Source recovery acceptance: request -> tagged IDR -> output barrier. */
fun main() {
    requestAfterReliableFallbackStillReachesEncoder()
    val effects = mutableListOf<StandardSourceMediaRecoveryEffect>()
    val runtime = StandardSourceMediaRecoveryRuntime(9, effects::add)
    try {
        runtime.lossDetected()
        check(effects.map { it::class } == listOf(
            StandardSourceMediaRecoveryEffect.Pause::class,
            StandardSourceMediaRecoveryEffect.Request::class,
            StandardSourceMediaRecoveryEffect.Arm::class,
        )) { "loss did not request a reliable anchor: $effects" }
        val anchor = checkNotNull(runtime.pendingAnchor(301))
        check(effects.last() == StandardSourceMediaRecoveryEffect.Submit(anchor))
        runtime.localSubmitted(anchor)
        check(runtime.snapshot().state == 4)
        runtime.receiverAccepted(anchor)
        check(runtime.snapshot().state == 5)
        runtime.receiverOutput(anchor)
        check(runtime.snapshot().state == 1 && runtime.snapshot().auxiliaryActive)

        val high = MediaRecoveryIdentity(
            generation = 0xfedc_ba98_7654_3210uL.toLong(),
            recoveryId = 0xffff_ffff_0000_0001uL.toLong(),
            sourceFrameId = 0x89ab_cdefu.toLong(),
        )
        val encoded = checkNotNull(MediaRecoveryNative.encode(MediaRecoveryWireType.Anchor, high))
        check(MediaRecoveryNative.decode(encoded, MediaRecoveryWireType.Anchor) == high)
        check(MediaRecoveryNative.decode(encoded, MediaRecoveryWireType.Accepted) == null)
        println("ok: Android Source uses Rust media recovery for a tagged fresh IDR")
        println("ok: Android recovery anchor wire round-trips through the canonical Rust codec")
    } finally {
        runtime.close()
    }
}

private fun requestAfterReliableFallbackStillReachesEncoder() {
    val scheduler = Executors.newSingleThreadScheduledExecutor()
    val requests = AtomicInteger(0)
    val owner = StandardSourceMediaRecoveryOwner(
        scheduler = scheduler,
        dispatch = { it() },
        isTerminal = { false },
        sealFrame = { _, _, payload -> payload.copyOf() },
        requestKeyframe = { requests.incrementAndGet() },
        log = {},
    )
    try {
        owner.begin(9)
        owner.request()
        check(requests.get() == 1) { "initial recovery request did not reach the encoder" }
        repeat(3) {
            val snapshot = checkNotNull(owner.snapshotForTesting())
            owner.timeoutForTesting(
                snapshot.generation,
                checkNotNull(snapshot.recoveryId),
                checkNotNull(snapshot.timerId),
            )
        }
        check(owner.snapshotForTesting()?.state ==
            StandardSourceMediaRecoveryRuntime.STATE_FALLBACK_RELIABLE)
        val beforeFallbackRequest = requests.get()
        owner.request()
        check(requests.get() == beforeFallbackRequest + 1) {
            "request_keyframe was swallowed after reliable fallback"
        }
        println("ok: post-fallback request_keyframe still reaches the ordinary reliable IDR path")
    } finally {
        owner.close()
        scheduler.shutdownNow()
    }
}
