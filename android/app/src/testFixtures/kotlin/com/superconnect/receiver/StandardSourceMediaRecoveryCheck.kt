package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameCodec
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.net.SocketAddress
import java.util.Collections
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger

/** Production-shaped Android Source recovery acceptance: request -> tagged IDR -> output barrier. */
fun main() {
    val reordered = ControlPause.values().filterNot { controlsFollowSocketOrder(it) }
    check(reordered.isEmpty()) { "CONTROL formation differs from physical write order for $reordered" }
    println("ok: delayed configuration, recovery and heartbeat preserve CONTROL write order")
    println("ok: cancelled priority work never forms a frame and borrowed buffers survive flush")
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

private enum class ControlPause { Configuration, Recovery, Heartbeat, CancelledHeartbeat }

/** Keep a real transport writer just outside its send critical section while its peer writes. */
private fun controlsFollowSocketOrder(pause: ControlPause): Boolean {
    val established = CountDownLatch(1)
    val held = CountDownLatch(1)
    val proceed = CountDownLatch(1)
    val finished = CountDownLatch(1)
    val configured = CountDownLatch(1)
    val armed = AtomicBoolean(pause == ControlPause.Configuration)
    val holdPriority = pause == ControlPause.Heartbeat || pause == ControlPause.CancelledHeartbeat
    val hook = if (holdPriority) "priority-write" else "write-claimed"
    val borrowed = Collections.synchronizedList(mutableListOf<ByteArray>())
    val writes = Collections.synchronizedList(mutableListOf<ByteArray>())
    val formed = Collections.synchronizedList(mutableListOf<ByteArray>())
    val initial = if (pause == ControlPause.Configuration) 0 else 1
    val overtook = CountDownLatch(1)
    val stopped = CountDownLatch(1)
    val socket = object : Socket() {
        private val input = object : InputStream() {
            override fun read(): Int { stopped.await(); return -1 }
        }
        private val output = object : OutputStream() {
            override fun write(value: Int) = error("whole-frame write required")
            override fun write(bytes: ByteArray, offset: Int, length: Int) {
                borrowed.add(bytes)
                writes.add(bytes.copyOfRange(offset, offset + length))
            }
            override fun flush() {
                check(borrowed.last().contentEquals(writes.last())) { "packet retired before flush" }
                when (writes.size) {
                    initial + 1 -> overtook.countDown()
                    initial + 2 -> finished.countDown()
                }
            }
        }
        override fun connect(endpoint: SocketAddress?, timeout: Int) = Unit
        override fun getInputStream(): InputStream = input
        override fun getOutputStream(): OutputStream = output
        override fun close() { stopped.countDown(); super.close() }
    }
    val transport = StandardTcpDialTransport(socketFactory = { socket }, routeUseHook = {
        if (it == hook && armed.compareAndSet(true, false)) {
            held.countDown()
            check(proceed.await(5, TimeUnit.SECONDS)) { "held writer never released" }
        }
    })
    val recovery = StandardSourceMediaRecoveryRuntime(102, {})
    fun form(channel: Int, flags: Int, payload: ByteArray): ByteArray =
        FrameCodec.encode(channel, flags, payload).also {
            if (channel == Channel.CONTROL.value) formed.add(it.copyOf())
        }
    fun heartbeat() = check(standardSourceSendHeartbeat(9, true, transport, ::form) {
        error("unexpected heartbeat rejection")
    })
    val writer = StandardSourceMediaWriter(
        streamEpoch = 102, send = transport::trySend, frame = ::form,
        requestKeyframe = {}, fatal = { reason, _ -> error("unexpected writer failure: $reason") },
        recoveryAnchor = { sourceFrameId ->
            recovery.pendingAnchor(sourceFrameId) { identity ->
                val payload = checkNotNull(MediaRecoveryNative.encode(MediaRecoveryWireType.Anchor, identity))
                StandardSourcePreparedRecovery(identity, payload)
            }
        },
        recoverySubmitted = recovery::localSubmitted,
        sendControl = { payload, video -> transport.trySendControl(payload, video, ::form) },
    )
    try {
        transport.onConnected = { established.countDown() }
        transport.connect(StandardSourceEndpoint("127.0.0.1", 9))
        check(established.await(5, TimeUnit.SECONDS))
        check(writer.start(StandardSourceVideoConfiguration(640, 480, 30), configured::countDown))
        if (pause != ControlPause.Configuration) {
            check(configured.await(5, TimeUnit.SECONDS))
            armed.set(true)
            if (holdPriority) heartbeat() else {
                recovery.lossDetected()
                check(writer.offer(StandardEncodedAccessUnit(
                    byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 1_000)))
            }
        }
        check(held.await(5, TimeUnit.SECONDS)) { "$pause did not reach transport" }
        if (pause == ControlPause.CancelledHeartbeat) {
            transport.close()
            proceed.countDown()
            check(transport.closeAndDrain(2_000))
            return formed.size == 1 && writes.size == 1
        }
        if (pause == ControlPause.Heartbeat) {
            check(writer.reconfigure(StandardSourceVideoConfiguration(800, 480, 30)) { check(it) })
        } else heartbeat()
        check(overtook.await(5, TimeUnit.SECONDS)) { "$pause blocked concurrent control admission" }
        proceed.countDown()
        check(finished.await(5, TimeUnit.SECONDS))
        check(formed.size == initial + 2 && writes.size == formed.size)
        return formed.indices.all { index ->
            val expected = formed[index]
            val actual = writes[index]
            // The recovery write also contains its adjacent IDR.
            actual.size >= expected.size && expected.indices.all { actual[it] == expected[it] }
        }
    } finally {
        proceed.countDown()
        check(transport.closeAndDrain(2_000))
        writer.close()
        recovery.close()
        check(borrowed.all { packet -> packet.all { it == 0.toByte() } }) { "packet retained after drain" }
    }
}
