package com.superconnect.receiver

import com.superconnect.protocol.AuthCrypto
import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameCodec
import com.superconnect.protocol.FrameDecoder
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import org.json.JSONObject

private class MemoryPairSecretStore : PairSecretStore {
    private val values = ConcurrentHashMap<String, ByteArray>()
    override fun secret(peerId: String): ByteArray? = values[peerId]?.copyOf()
    override fun storeIfAbsent(secret: ByteArray, peerId: String): PairSecretWriteResult {
        val owned = secret.copyOf()
        val existing = values.putIfAbsent(peerId, owned)
        return when {
            existing == null -> PairSecretWriteResult.Inserted
            existing.contentEquals(secret) -> PairSecretWriteResult.Unchanged
            else -> PairSecretWriteResult.Conflict
        }
    }
    override fun remove(peerId: String) { values.remove(peerId) }
}

private data class Trace(val source: StandardSourceSessionDriver, val enrolled: Boolean)

private fun receiverProgressJson(
    sessionGeneration: Long,
    decoderGeneration: Long,
    count: Long,
): JSONObject = JSONObject()
    .put("type", "receiver_progress")
    .put("schemaVersion", 1)
    .put("sessionGeneration", sessionGeneration)
    .put("decoderGeneration", decoderGeneration)
    .put("receiverComplete", count + 3)
    .put("decoderSubmitted", count + 2)
    .put("decoderOutput", count + 1)
    .put("renderCalled", count)
    .put("lastReceiverCompleteFrameId", count + 103)
    .put("lastDecoderSubmittedFrameId", count + 102)
    .put("lastDecoderOutputFrameId", count + 101)
    .put("lastRenderCalledFrameId", count + 100)
    .put("awaitingKeyframe", false)

private fun receiverProgressOwnerIsReplaceableAndGenerationScoped() {
    val owner = StandardSourceReceiverProgressOwner()
    check(owner.begin(7))
    val first = receiverProgressJson(70, 11, 5)
    val firstSource = first.toString()
    fun bytes(value: String): ByteArray = value.toByteArray(Charsets.UTF_8)
    check(owner.receive(bytes(firstSource), StandardSourceSessionPhase.Ready) == null)
    check(owner.snapshot().latest?.renderCalled == 5L)

    check(owner.receive(bytes(firstSource), StandardSourceSessionPhase.Streaming) ==
        StandardSourceReceiverProgressRejection.Duplicate)
    check(owner.receive(bytes(receiverProgressJson(70, 11, 4).toString()), StandardSourceSessionPhase.Streaming) ==
        StandardSourceReceiverProgressRejection.CounterRegression)
    check(owner.receive(bytes(receiverProgressJson(70, 10, 6).toString()), StandardSourceSessionPhase.Streaming) ==
        StandardSourceReceiverProgressRejection.StaleGeneration)
    check(owner.receive(bytes(receiverProgressJson(69, 12, 6).toString()), StandardSourceSessionPhase.Streaming) ==
        StandardSourceReceiverProgressRejection.StaleGeneration)
    check(owner.receive(bytes(receiverProgressJson(70, 12, 6).put("schemaVersion", 2).toString()),
        StandardSourceSessionPhase.Streaming) == StandardSourceReceiverProgressRejection.Malformed)
    check(owner.receive(bytes(receiverProgressJson(70, 12, 6).put("awaitingKeyframe", "false").toString()),
        StandardSourceSessionPhase.Streaming) == StandardSourceReceiverProgressRejection.Malformed)
    val malformed = listOf(
        firstSource.dropLast(1) + ",\"renderCalled\":5}",
        receiverProgressJson(70, 12, 6).put("presented", 999).toString(),
        firstSource.replace("receiver_progress", "receiver_\\u0070rogress"),
        firstSource.replace("receiver_progress", "receiver_progressé"),
        firstSource.replace("\"decoderGeneration\":11", "\"decoderGeneration\":1.0"),
        firstSource.replace("\"decoderGeneration\":11", "\"decoderGeneration\":1e0"),
        firstSource + " trailing",
        firstSource.replace("\"decoderGeneration\":11", "\"decoderGeneration\":{}"),
        firstSource.replace("\"decoderGeneration\":11", "\"decoderGeneration\":null"),
        """{"schemaVersion":1,"type":"receiver_progress","sessionGeneration":70""",
    )
    malformed.forEach { source ->
        check(owner.receive(bytes(source), StandardSourceSessionPhase.Streaming) ==
            StandardSourceReceiverProgressRejection.Malformed) { source }
    }
    check(owner.snapshot().latest?.renderCalled == 5L) { "rejection replaced last good report" }
    check(owner.snapshot().rejectedRecords == 16L)

    val resetOwner = StandardSourceReceiverProgressOwner()
    check(resetOwner.begin(1))
    check(resetOwner.receive(bytes(receiverProgressJson(44, 11, 100).toString()),
        StandardSourceSessionPhase.Streaming) == null)
    check(resetOwner.receive(bytes(receiverProgressJson(44, 12, 1).toString()),
        StandardSourceSessionPhase.Streaming) == null)
    check(resetOwner.snapshot().latest?.decoderGeneration == 12L)
    check(resetOwner.snapshot().latest?.renderCalled == 1L) {
        "decoder reset incorrectly compared counters across generations"
    }

    check(owner.begin(8))
    check(owner.snapshot() == StandardSourceReceiverProgressSnapshot.Empty) {
        "reconnect retained the previous owner's diagnostic"
    }
    check(owner.receive(bytes(receiverProgressJson(99, 1, 1).toString()),
        StandardSourceSessionPhase.Ready) == null)
    check(owner.snapshot().latest?.sessionGeneration == 99L) {
        "new owner did not bind its receiver-local generation"
    }
}

private fun receiverProgressSnapshot(generation: Long, count: Long) = ReceiverProgressSnapshot(
    phase = ReceiverProgressPhase.Active,
    fatalReason = 0,
    bottleneck = ReceiverProgressBottleneck.RenderCalled,
    trackedFrames = 4,
    inFlightFrames = 1,
    generation = generation,
    phaseAgeUs = 10,
    stageCounts = longArrayOf(count + 3, count + 2, count + 1, count, 0),
    latestSourceFrameIds = longArrayOf(count + 103, count + 102, count + 101, count + 100, 0),
    lastStageLatencyUs = longArrayOf(1, 2, 3, 4),
    maxStageLatencyUs = longArrayOf(2, 3, 4, 5),
    ignoredCounts = LongArray(9),
    bottleneckSourceFrameId = count + 100,
    bottleneckAgeUs = 5,
    resetCount = 0,
    recoveryCount = 0,
    fatalCount = 0,
)

private fun awaitSource(message: String, predicate: () -> Boolean) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(5)
    while (!predicate() && System.nanoTime() < deadline) Thread.sleep(5)
    check(predicate()) { message }
}

private fun runLoopback(
    sourceStore: MemoryPairSecretStore,
    receiverStore: MemoryPairSecretStore,
    peerBye: Boolean = false,
    origin: ListenerOrigin = ListenerOrigin.Wireless,
): Trace {
    val server = ServerSocket(0, 1, InetAddress.getLoopbackAddress())
    val sourceReady = CountDownLatch(1)
    val receiverReady = CountDownLatch(1)
    val receiverFailure = AtomicReference<Throwable?>()
    val enrolled = AtomicReference(false)
    val receiverRef = AtomicReference<Session?>()
    val socketRef = AtomicReference<java.net.Socket?>()
    val receiverVideo = CountDownLatch(1)
    val progressClock = AtomicLong(0)
    val publishProgress = AtomicReference<((Long) -> ReceiverProgressFeedbackResult)?>(null)
    val sendRawControl = AtomicReference<((String) -> Unit)?>(null)
    val sendPeerBye = AtomicReference<(() -> Unit)?>(null)
    val delayedWriter = AtomicReference<Thread?>()
    val atAdmission = CountDownLatch(1)
    val releaseAdmission = CountDownLatch(1)

    thread(name = "sc-source-loopback-receiver", isDaemon = true) {
        try {
            val socket = server.accept()
            socket.tcpNoDelay = true
            socketRef.set(socket)
            val writeLock = Any()
            val writeFrame: (ByteArray) -> Unit = { bytes -> synchronized(writeLock) {
                socket.getOutputStream().write(bytes)
                socket.getOutputStream().flush()
            } }
            val nextWriteOperation = AtomicLong(1)
            val frameWriter = OrderedFrameWriter { bytes, binding, completion ->
                check((binding == null) == (completion == null))
                if (Thread.currentThread() === delayedWriter.get()) {
                    atAdmission.countDown()
                    check(releaseAdmission.await(8, TimeUnit.SECONDS))
                }
                val operation = WriteOperationId(nextWriteOperation.getAndIncrement())
                try {
                    writeFrame(bytes)
                    if (binding != null && completion != null) {
                        completion(WriteCompletion(
                            operation, binding, WriteCompletionResult.Written))
                    }
                } catch (error: Throwable) {
                    if (binding != null && completion != null) {
                        completion(WriteCompletion(
                            operation, binding, WriteCompletionResult.Failed))
                    } else {
                        throw error
                    }
                }
                operation
            }
            val receiver = Session(
                frameWriter = frameWriter,
                listenerOrigin = origin,
                ownerId = 7,
                caps = ReceiverCaps(listOf("h264"), true, 1920, 1080, 1f, 60f),
                deviceName = "Loopback Receiver",
                peerId = "android-receiver",
                productProfileV2 = ProductPolicy.intentProductProfileV2,
            )
            receiverRef.set(receiver)
            receiver.trustGate = { peerId, _, wired, _, peerKey, prompt, settle ->
                check(wired == (origin == ListenerOrigin.Wired))
                val existing = receiverStore.secret(peerId)
                if (existing != null) {
                    settle(Session.TrustDecision.Steady(existing))
                } else {
                    check(peerKey)
                    val secret = AuthCrypto.newSecret()
                    val (privateKey, publicKey) = AuthCrypto.newEphemeralKeyPair()
                    prompt()
                    enrolled.set(true)
                    settle(Session.TrustDecision.Enroll(secret, privateKey, publicKey) {
                        receiverStore.storeIfAbsent(secret, peerId) in setOf(
                            PairSecretWriteResult.Inserted,
                            PairSecretWriteResult.Unchanged,
                        )
                    })
                }
            }
            receiver.onAuthenticationReady = { true }
            receiver.onReady = { receiverReady.countDown() }
            receiver.onVideo = {
                receiverVideo.countDown()
                false // test observer does not retain payload ownership
            }
            receiver.onFatal = { receiverFailure.compareAndSet(null, IllegalStateException(
                "receiver session fatal")) }
            val publisher = ReceiverProgressFeedbackPublisher(
                sendReliableReplaceableControl = { generation, json ->
                    generation == receiver.generation &&
                        receiver.sendApplicationFrame(Channel.CONTROL.value, 0, json.toByteArray())
                },
                nowMs = progressClock::get,
            )
            check(publisher.begin(receiver.generation))
            publishProgress.set { count ->
                progressClock.addAndGet(1_000)
                publisher.publish(receiver.generation, 11,
                    receiverProgressSnapshot(11, count), awaitingKeyframe = false)
            }
            sendRawControl.set { json -> check(receiver.sendApplicationFrame(
                Channel.CONTROL.value, 0, json.toByteArray())) { "receiver secure CONTROL unavailable" } }
            sendPeerBye.set {
                val payload = checkNotNull(SessionControlNative.nativeEncode(
                    SessionControlNative.KIND_BYE, 0, 0, 0, 0, 0))
                try {
                    check(receiver.sendApplicationFrame(Channel.CONTROL.value, 0, payload)) {
                        "receiver secure BYE unavailable"
                    }
                } finally {
                    payload.fill(0)
                }
            }
            val input = socket.getInputStream()
            val buffer = ByteArray(64 * 1024)
            while (!socket.isClosed) {
                val count = input.read(buffer)
                if (count < 0) break
                if (count > 0) receiver.onBytes(buffer.copyOf(count))
            }
        } catch (error: Throwable) {
            if (!server.isClosed) receiverFailure.compareAndSet(null, error)
        }
    }

    val source = StandardSourceSessionDriver(
        localPeerId = "android-standard-source",
        deviceName = "STANDARD Source",
        endpoint = StandardSourceEndpoint("127.0.0.1", server.localPort),
        sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
        store = sourceStore,
        trustedLocal = false,
    )
    source.onSnapshot = { if (it.phase == StandardSourceSessionPhase.Ready) sourceReady.countDown() }
    source.start()
    if (!sourceReady.await(10, TimeUnit.SECONDS)) {
        receiverFailure.get()?.let { throw it }
        error("source did not reach Ready: ${source.snapshot()}")
    }
    check(receiverReady.await(10, TimeUnit.SECONDS)) { "receiver did not reach Ready" }
    receiverFailure.get()?.let { throw it }
    check(source.snapshot().phase == StandardSourceSessionPhase.Ready)
    check(source.snapshot().peerFrameMetaVersion == 2)
    check(source.snapshot().canRequestProjection)
    check(source.artifactCountForTesting() == 0) {
        "source authentication artifacts survived successful mutual authentication"
    }
    check(sourceStore.secret("android-receiver") != null)
    check(receiverStore.secret("android-standard-source") != null)
    val passive = checkNotNull(receiverRef.get())
    check(passive.runtimeBinding()?.inputPolicy == IntentV2InputPolicy.ViewOnly)
    val text = checkNotNull(ControlEnvelopeNative.encodeText("must stay local"))
    val reset = checkNotNull(InputOwnershipNative.nativeEncodeInputReset("right_alt"))
    check(!passive.sendApplicationFrame(Channel.INPUT.value, 0, byteArrayOf(1)))
    check(!passive.sendApplicationFrame(Channel.CONTROL.value, 0, text))
    check(!passive.sendApplicationFrame(Channel.CONTROL.value, 0, reset))
    text.fill(0)
    reset.fill(0)
    val keyframeRequests = AtomicInteger(0)
    val keyframeRequested = CountDownLatch(1)
    source.onKeyframeRequested = {
        keyframeRequests.incrementAndGet()
        keyframeRequested.countDown()
    }
    receiverRef.get()?.requestKeyframe()
    check(keyframeRequested.await(2, TimeUnit.SECONDS)) {
        "exact request_keyframe did not reach the STANDARD source"
    }
    check(keyframeRequests.get() == 1) { "request_keyframe callback was not exactly once" }
    source.fireTimerForTesting(source.pendingTimerForTesting() + 1)
    check(source.snapshot().phase == StandardSourceSessionPhase.Ready)

    val configured = CountDownLatch(1)
    check(source.beginMedia(41, StandardSourceVideoConfiguration(640, 480, 30), configured::countDown))
    check(configured.await(2, TimeUnit.SECONDS))
    check(source.submitMedia(StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65), true, presentationTimeUs = 7_000,
    )))
    check(receiverVideo.await(2, TimeUnit.SECONDS)) { "production receiver did not accept VIDEO" }
    awaitSource("source did not enter Streaming") {
        source.snapshot().phase == StandardSourceSessionPhase.Streaming
    }

    // Hold real progress after sealing but before the writer accepts it. A keyframe request
    // on another thread must wait, then both records must reach the production source.
    val publication = AtomicReference<ReceiverProgressFeedbackResult?>()
    val progressThread = thread(start = false, isDaemon = true) {
        publication.set(publishProgress.get()?.invoke(1))
    }
    delayedWriter.set(progressThread)
    progressThread.start()
    check(atAdmission.await(2, TimeUnit.SECONDS))
    val keyframeThread = thread(isDaemon = true) { passive.requestKeyframe() }
    try {
        awaitSource("keyframe writer never reached the session monitor") {
            keyframeThread.state == Thread.State.BLOCKED || !keyframeThread.isAlive
        }
        check(keyframeThread.isAlive) { "keyframe request overtook a sealed receiver progress record" }
    } finally {
        releaseAdmission.countDown()
    }
    progressThread.join(2_000)
    keyframeThread.join(2_000)
    check(!progressThread.isAlive && !keyframeThread.isAlive)
    check(publication.get() == ReceiverProgressFeedbackResult.Sent)
    awaitSource("ordered progress and concurrent keyframe request did not both arrive") {
        source.snapshot().receiverProgressDiagnostic.latest?.renderCalled == 1L &&
            keyframeRequests.get() == 2
    }
    for (count in 2L..3L) {
        check(publishProgress.get()?.invoke(count) == ReceiverProgressFeedbackResult.Sent)
    }
    awaitSource("periodic receiver_progress was not published") {
        source.snapshot().receiverProgressDiagnostic.latest?.renderCalled == 3L
    }
    val receiverGeneration = checkNotNull(receiverRef.get()).generation
    val raw = checkNotNull(sendRawControl.get())
    raw(receiverProgressJson(receiverGeneration, 11, 3).toString())
    raw(receiverProgressJson(receiverGeneration + 1, 11, 4).toString())
    raw(receiverProgressJson(receiverGeneration, 10, 4).toString())
    raw(receiverProgressJson(receiverGeneration, 11, 2).toString())
    awaitSource("replaceable diagnostic rejections were not recorded") {
        source.snapshot().receiverProgressDiagnostic.rejectedRecords == 4L
    }
    check(source.snapshot().receiverProgressDiagnostic.latest?.renderCalled == 3L)
    check(source.snapshot().phase == StandardSourceSessionPhase.Streaming)
    receiverFailure.get()?.let { throw it }
    check(publishProgress.get()?.invoke(4) == ReceiverProgressFeedbackResult.Sent)
    awaitSource("valid progress did not recover after rejected diagnostics") {
        source.snapshot().receiverProgressDiagnostic.latest?.renderCalled == 4L
    }

    if (peerBye) {
        checkNotNull(sendPeerBye.get()).invoke()
        awaitSource("canonical peer BYE did not close the production source session") {
            source.snapshot().phase == StandardSourceSessionPhase.Closed
        }
        check(source.snapshot().failureClass == StandardSourceSessionFailure.UserCancelled) {
            "canonical peer BYE was not classified as an intentional stop: ${source.snapshot()}"
        }
        check(source.snapshot().failure == "peer stopped") {
            "canonical peer BYE lost its terminal detail: ${source.snapshot()}"
        }
    }
    source.close()
    source.close()
    check(source.snapshot().phase == StandardSourceSessionPhase.Closed)
    check(source.artifactCountForTesting() == 0)
    check(source.snapshot().receiverProgressDiagnostic == StandardSourceReceiverProgressSnapshot.Empty)
    receiverRef.get()?.dispose()
    socketRef.get()?.close()
    server.close()
    return Trace(source, enrolled.get())
}

private class SilentTransport : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null
    var closes = 0
    override fun connect(endpoint: StandardSourceEndpoint) { onConnected?.invoke() }
    override fun trySend(bytes: ByteArray): Boolean = true
    override fun close() { closes += 1 }
}

private class ProbeTransport : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null
    val sent = mutableListOf<ByteArray>()
    override fun connect(endpoint: StandardSourceEndpoint) { onConnected?.invoke() }
    override fun trySend(bytes: ByteArray): Boolean = sent.add(bytes.copyOf())
    override fun close() = Unit
}

/** Production-session transport that completes connect on its socket thread, as the real dialer does. */
private class HelloWriteProbeTransport(
    private val acceptWrite: Boolean,
    private val writeCompleted: CountDownLatch = CountDownLatch(0),
) : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null
    private val closed = AtomicBoolean(false)
    private val worker = AtomicReference<Thread?>()
    val physicalCloses = AtomicInteger(0)
    val frames = java.util.Collections.synchronizedList(mutableListOf<ByteArray>())

    override fun connect(endpoint: StandardSourceEndpoint) {
        val created = thread(name = "sc-source-hello-probe", isDaemon = true, start = false) {
            try { onConnected?.invoke() } finally { worker.compareAndSet(Thread.currentThread(), null) }
        }
        check(worker.compareAndSet(null, created)) { "hello probe transport reused" }
        created.start()
    }

    override fun trySend(bytes: ByteArray): Boolean {
        if (!acceptWrite || closed.get()) return false
        frames += bytes.copyOf()
        writeCompleted.countDown()
        return true
    }

    override fun close() {
        if (closed.compareAndSet(false, true)) {
            physicalCloses.incrementAndGet()
            synchronized(frames) {
                frames.forEach { it.fill(0) }
                frames.clear()
            }
        }
    }

    override fun closeAndDrain(timeoutMs: Long): Boolean {
        close()
        val owned = worker.get()
        if (owned === Thread.currentThread()) return false
        if (owned != null && timeoutMs > 0) owned.join(timeoutMs)
        return worker.get() == null
    }
}

private class HelloFallbackPlatform(
    val rejected: HelloWriteProbeTransport,
    val fallback: HelloWriteProbeTransport,
) : StandardSourceConnectionPlatform {
    private val value = StandardSourcePathObservation(11, "wifi-a", 21, "default-a")
    private var started = false
    var closes = 0

    override fun start(observer: (StandardSourcePathObservation) -> Unit) {
        check(!started)
        started = true
        observer(value)
    }

    override fun observation() = value
    override fun discoveryFingerprint() = value.toString()

    override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport {
        check(started)
        val kind = if (defaultRoute) StandardSourceDialRouteKind.Default
            else StandardSourceDialRouteKind.Preferred
        val identity = if (defaultRoute) checkNotNull(value.defaultIdentity)
            else checkNotNull(value.preferredIdentity)
        val fingerprint = if (defaultRoute) checkNotNull(value.defaultFingerprint)
            else checkNotNull(value.preferredFingerprint)
        return StandardSourceRouteTransport(
            kind, identity, fingerprint,
            if (defaultRoute) fallback else rejected,
        )
    }

    override fun close() { started = false; closes += 1 }
}

/**
 * Run B closed the first socket before HELLO and the old artifact promoted that close to an
 * untyped Terminal. Exercise the real session callback ordering: a failed preferred-route HELLO
 * is drained, retained as a typed NetworkDown cause, and the default-route attempt writes HELLO.
 */
private fun preHelloWriteFailureFallsBackWithoutUntypedTerminal() {
    val fallbackWritten = CountDownLatch(1)
    val preferred = HelloWriteProbeTransport(acceptWrite = false)
    val fallback = HelloWriteProbeTransport(acceptWrite = true, fallbackWritten)
    val platform = HelloFallbackPlatform(preferred, fallback)
    val logs = java.util.Collections.synchronizedList(mutableListOf<String>())
    val terminals = java.util.Collections.synchronizedList(
        mutableListOf<StandardSourceRecoverySnapshot>(),
    )
    val owner = StandardSourceConnectionRecoveryOwner(
        endpoint = StandardSourceEndpoint("10.0.2.2", 8888),
        platform = platform,
        createSession = { transport ->
            StandardSourceSessionDriver(
                localPeerId = "android-pre-hello-source",
                deviceName = "Android Pre-Hello Source",
                endpoint = StandardSourceEndpoint("10.0.2.2", 8888),
                sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
                store = MemoryPairSecretStore(),
                transport = transport,
                log = logs::add,
            )
        },
        firstRequestId = 8_001,
        log = logs::add,
    )
    owner.onSnapshot = { snapshot ->
        if (snapshot.phase == StandardSourceRecoveryPhase.Terminal) terminals += snapshot
    }
    try {
        owner.start()
        check(fallbackWritten.await(5, TimeUnit.SECONDS)) {
            "failed preferred HELLO did not reach a default-route HELLO write"
        }
        awaitSource("fallback source session did not publish Authenticating") {
            owner.snapshot().session?.phase == StandardSourceSessionPhase.Authenticating
        }
        val snapshot = owner.snapshot()
        check(snapshot.phase == StandardSourceRecoveryPhase.Recovering &&
            snapshot.session?.phase == StandardSourceSessionPhase.Authenticating) {
            "pre-HELLO close escaped recovery before fallback write: $snapshot"
        }
        check(snapshot.recoveryFailure == StandardSourceConnectionFailure.NetworkDown &&
            snapshot.detail == "hello send failed") {
            "failed HELLO was detached without its typed recovery cause: $snapshot"
        }
        val trace = synchronized(logs) { logs.toList() }
        check(trace.count { it == "source handshake stage=native_marker outcome=completed" } == 2 &&
            trace.count { it == "source handshake stage=transport_opened outcome=completed" } == 2 &&
            trace.count { it == "source handshake stage=hello_encode outcome=completed" } == 2 &&
            trace.count { it == "source handshake stage=hello_write outcome=failed" } == 1 &&
            trace.count { it == "source handshake stage=hello_write outcome=completed" } == 1 &&
            trace.any { it.contains("source recovery phase=Recovering") &&
                it.endsWith("failure=network") }) {
            "pre-HELLO completion stages were not attributable: $trace"
        }
        check(terminals.isEmpty()) { "pre-HELLO close published an untyped Terminal: $terminals" }
        check(preferred.physicalCloses.get() == 1) {
            "failed preferred HELLO socket was not physically closed exactly once"
        }
        val encoded = synchronized(fallback.frames) { fallback.frames.single().copyOf() }
        try {
            val decoder = FrameDecoder()
            val frame = try { decoder.push(encoded).single() } finally { decoder.close() }
            check(frame.channel == Channel.CONTROL.value)
            check(standardSourceConsumeHelloWire(frame.payload) { hello ->
                check(hello.kind == SessionHelloWireNative.KIND_HELLO &&
                    hello.platform == "android" && hello.desiredRole == "host") {
                    "fallback route did not carry the initiator HELLO: $hello"
                }
            }) { "fallback route write was not a canonical HELLO" }
            frame.payload.fill(0)
        } finally { encoded.fill(0) }
    } finally {
        owner.close()
    }
    check(platform.closes == 1 && fallback.physicalCloses.get() == 1) {
        "HELLO fallback fixture did not drain platform and replacement socket exactly once"
    }
}

private fun sourceMediaContractIsExplicitAndFailClosed() {
    fun probe(frameMetaVersion: Int?): StandardSourceSessionSnapshot {
        val transport = ProbeTransport()
        val source = StandardSourceSessionDriver(
            localPeerId = "media-contract-source",
            deviceName = "Media Contract Source",
            endpoint = StandardSourceEndpoint("127.0.0.1", 9),
            sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
            store = MemoryPairSecretStore(),
            transport = transport,
            trustedLocal = false,
        )
        source.start()
        val helloFrame = FrameDecoder().push(transport.sent.single()).single()
        val hello = JSONObject(String(helloFrame.payload, Charsets.UTF_8))
        check(hello.getInt("frameMetaVersion") == 2) {
            "STANDARD source hello did not explicitly select frame metadata v2: $hello"
        }
        check(hello.getString("projectionMode") == "mirror") {
            "STANDARD source hello did not select the active MIRROR workspace policy: $hello"
        }
        val ack = JSONObject()
            .put("type", "hello_ack")
            .put("role", "mac")
            .put("protocolVersion", 2)
            .put("peerId", "mac-sink")
            .put("supportedRoles", org.json.JSONArray(listOf("receiver")))
            .put("acceptedRole", "receiver")
            .put("capabilityIntentNegotiationVersion", 2)
        if (frameMetaVersion != null) ack.put("frameMetaVersion", frameMetaVersion)
        transport.onBytes?.invoke(FrameCodec.encode(
            Channel.CONTROL, 0, ack.toString().toByteArray(Charsets.UTF_8)))
        val snapshot = source.snapshot()
        source.close()
        return snapshot
    }

    for (version in listOf<Int?>(null, 1)) {
        val snapshot = probe(version)
        check(snapshot.phase == StandardSourceSessionPhase.Failed) {
            "selected source media accepted frameMetaVersion=$version: $snapshot"
        }
        check(snapshot.failure?.contains("frame metadata v2") == true) {
            "selected source media inferred another version for frameMetaVersion=$version: $snapshot"
        }
    }
}

private fun timerIsFailClosed() {
    val transport = SilentTransport()
    val source = StandardSourceSessionDriver(
        localPeerId = "timer-source",
        deviceName = "Timer Source",
        endpoint = StandardSourceEndpoint("127.0.0.1", 9),
        sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
        store = MemoryPairSecretStore(),
        transport = transport,
        trustedLocal = false,
    )
    source.start()
    val token = source.pendingTimerForTesting()
    check(token > 0)
    source.fireTimerForTesting(token + 1)
    check(source.snapshot().phase == StandardSourceSessionPhase.Authenticating)
    source.fireTimerForTesting(token)
    check(source.snapshot().phase == StandardSourceSessionPhase.Failed)
    check(source.snapshot().failure?.contains("timed out") == true)
    check(source.artifactCountForTesting() == 0) { "fatal timeout retained authentication artifacts" }
    check(transport.closes == 1)
    source.close()
}

private fun syntacticallyMalformedControlIsUnclaimedAndTerminal() {
    val transport = SilentTransport()
    val source = StandardSourceSessionDriver(
        localPeerId = "malformed-control-source",
        deviceName = "Malformed Control Source",
        endpoint = StandardSourceEndpoint("127.0.0.1", 9),
        sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
        store = MemoryPairSecretStore(),
        transport = transport,
        trustedLocal = false,
    )
    source.start()
    val payload = "{\"type\":\"receiver_progress\",\"schemaVersion\":1"
        .toByteArray(Charsets.UTF_8)
    val frame = FrameCodec.encode(Channel.CONTROL, 0, payload)
    try {
        transport.onBytes?.invoke(frame)
        check(source.snapshot().phase == StandardSourceSessionPhase.Failed)
        check(source.snapshot().failureClass == StandardSourceSessionFailure.ProtocolIncompatible)
    } finally {
        payload.fill(0)
        frame.fill(0)
        source.close()
    }
}

private fun outOfOrderAuthAckIsBounded() {
    val transport = SilentTransport()
    val source = StandardSourceSessionDriver(
        localPeerId = "auth-ack-pressure-source",
        deviceName = "Auth Ack Pressure Source",
        endpoint = StandardSourceEndpoint("127.0.0.1", 9),
        sourceProfile = ProductPolicy.sourceWorkspaceProfileV2,
        store = MemoryPairSecretStore(),
        transport = transport,
        trustedLocal = false,
    )
    source.start()
    check(source.snapshot().phase == StandardSourceSessionPhase.Authenticating)
    val baselineArtifacts = source.artifactCountForTesting()
    fun sendOutOfOrderAck() {
        val proof = ByteArray(32) { 7 }
        val ackPayload = checkNotNull(AuthWireNative.encode(AuthWireMessage.AuthAck(proof)))
        val frame = FrameCodec.encode(Channel.CONTROL, 0, ackPayload)
        proof.fill(0); ackPayload.fill(0)
        try { transport.onBytes?.invoke(frame) } finally { frame.fill(0) }
    }
    sendOutOfOrderAck()
    check(source.snapshot().phase == StandardSourceSessionPhase.Authenticating) {
        "first out-of-order auth_ack was not ignored: ${source.snapshot()}"
    }
    repeat(4_095) { sendOutOfOrderAck() }
    val finalArtifacts = source.artifactCountForTesting()
    check(finalArtifacts == baselineArtifacts) {
        "out-of-order auth_ack changed artifact count: baseline=$baselineArtifacts final=$finalArtifacts"
    }
    check(source.snapshot().phase == StandardSourceSessionPhase.Authenticating)
    check(!source.snapshot().canRequestProjection)
    source.close()
    check(source.artifactCountForTesting() == 0) { "explicit close retained authentication artifacts" }
}

private fun authenticationArtifactOwnerZeroizesEveryRelease() {
    val privateKey = ByteArray(32) { 0x11 }
    val publicKey = ByteArray(65) { 0x22 }
    val owner = StandardSourceSessionArtifactOwner(
        StandardSourceSessionArtifact.EnrollmentKey(privateKey, publicKey),
    )
    val callerOwned = ByteArray(32) { 0x33 }
    val copiedId = owner.putCopy(callerOwned)
    val ownedCopy = checkNotNull(owner.borrowBytes(copiedId))
    check(ownedCopy !== callerOwned && ownedCopy.contentEquals(callerOwned))
    owner.remove(copiedId)
    check(ownedCopy.all { it == 0.toByte() } && callerOwned.any { it != 0.toByte() }) {
        "artifact remove did not overwrite only the owner-held copy"
    }

    val adopted = ByteArray(32) { 0x44 }
    owner.takeBytes(adopted)
    owner.clear()
    check(owner.size() == 0 && adopted.all { it == 0.toByte() } &&
        privateKey.all { it == 0.toByte() } && publicKey.all { it == 0.toByte() }) {
        "artifact clear did not empty and overwrite every owned buffer"
    }

    val closeOwned = ByteArray(32) { 0x55 }
    owner.takeBytes(closeOwned)
    owner.close(); owner.close()
    check(owner.size() == 0 && closeOwned.all { it == 0.toByte() }) {
        "artifact close was not idempotent, empty, and zeroizing"
    }
    val rejected = ByteArray(32) { 0x66 }
    check(runCatching { owner.takeBytes(rejected) }.isFailure && rejected.all { it == 0.toByte() }) {
        "closed artifact owner did not zeroize rejected ownership transfer"
    }
    callerOwned.fill(0)
}

private fun sourceTerminalZeroizesAdoptedEnrollmentKey() {
    val privateKey = ByteArray(32) { 0x71 }
    val publicKey = ByteArray(65) { 0x72 }
    val crypto = object : StandardSourceAuthCrypto by AndroidStandardSourceAuthCrypto {
        override fun newEnrollmentKeyPair() = privateKey to publicKey
    }
    val source = StandardSourceSessionDriver(
        "secret-terminal-source", "Secret Terminal Source",
        StandardSourceEndpoint("127.0.0.1", 9), ProductPolicy.sourceWorkspaceProfileV2,
        MemoryPairSecretStore(), transport = SilentTransport(), crypto = crypto,
    )
    source.start()
    check(privateKey.any { it != 0.toByte() } && source.artifactCountForTesting() == 1)
    source.close()
    check(source.artifactCountForTesting() == 0 && privateKey.all { it == 0.toByte() } &&
        publicKey.all { it == 0.toByte() }) {
        "source terminal path did not overwrite its adopted enrollment key"
    }
}

fun main() {
    authenticationArtifactOwnerZeroizesEveryRelease()
    sourceControlBuffersAreWiped()
    sourceTerminalZeroizesAdoptedEnrollmentKey()
    sessionCleanupRetriesEachExactResource()
    sessionDrainWaitsForConcurrentCleanupWithinOneBudget()
    preHelloWriteFailureFallsBackWithoutUntypedTerminal()
    reentrantCleanupNeverHoldsTheDispatchLockAcrossPhysicalClose()
    synchronousObserverReentryNeverHoldsTheDispatchLockAcrossPhysicalClose()
    synchronousObserverReentryPreservesFifoDedupAndExactCounts()
    sessionConstructionIsTransactionalBeforeAndBetweenNativeOwners()
    receiverProgressOwnerIsReplaceableAndGenerationScoped()
    sourceMediaContractIsExplicitAndFailClosed()
    val sourceStore = MemoryPairSecretStore()
    val receiverStore = MemoryPairSecretStore()
    val first = runLoopback(sourceStore, receiverStore, origin = ListenerOrigin.Wired)
    check(first.enrolled)
    val steady = runLoopback(sourceStore, receiverStore)
    check(!steady.enrolled)
    runLoopback(sourceStore, receiverStore, peerBye = true, origin = ListenerOrigin.Wired)
    timerIsFailClosed()
    syntacticallyMalformedControlIsUnclaimedAndTerminal()
    outOfOrderAuthAckIsBounded()
    println("ok: STANDARD source TCP + Rust initiator enrollment/known-secret + strict v2 reach Ready")
    println("ok: exact request_keyframe control reaches the STANDARD encoder callback once")
    println("ok: synchronous observer reentry preserves FIFO, revision dedup, exact counts, and out-of-lock cleanup")
    println("ok: stale timer, deadline, close, out-of-order auth pressure, and projection boundaries fail closed")
}

private fun sourceControlBuffersAreWiped() {
    class ControlProbe : StandardSourceDialTransport {
        override var onConnected: (() -> Unit)? = null
        override var onBytes: ((ByteArray) -> Unit)? = null
        override var onClosed: (() -> Unit)? = null
        override var onFailure: ((String) -> Unit)? = null
        var regular: ByteArray? = null
        var priority: ByteArray? = null
        override fun connect(endpoint: StandardSourceEndpoint) = Unit
        override fun trySend(bytes: ByteArray): Boolean { regular = bytes; return true }
        override fun trySendPriority(bytes: ByteArray): Boolean { priority = bytes; return true }
        override fun close() = Unit
    }
    val transport = ControlProbe()
    val regularPayload = ByteArray(32) { 0x41 }
    val priorityPayload = ByteArray(32) { 0x42 }
    check(transport.sendSourceControl(regularPayload, FrameCodec::encode))
    check(regularPayload.all { it == 0.toByte() } &&
        checkNotNull(transport.regular).all { it == 0.toByte() }) {
        "regular source CONTROL retained encoder input or framed copy"
    }
    check(transport.sendSourcePriorityControl(priorityPayload, FrameCodec::encode))
    check(priorityPayload.all { it == 0.toByte() } &&
        checkNotNull(transport.priority).all { it == 0.toByte() }) {
        "priority source CONTROL retained encoder input or borrowed framed copy"
    }
}

private fun sessionCleanupRetriesEachExactResource() {
    val attempts = IntArray(4)
    val failures = mutableListOf<String>()
    fun firstThrow(index: Int): () -> Unit = {
        attempts[index] += 1
        if (attempts[index] == 1) error("synthetic cleanup failure")
    }
    val dispatch = StandardSourceSessionDispatch({}, firstThrow(0), firstThrow(1),
        firstThrow(2), firstThrow(3), { null }, { null },
        cleanupFailure = { resource, error -> failures += "$resource:${error.javaClass.simpleName}" })
    check(!dispatch.deliver(null, false, close = true, cleanup = true)) {
        "first cleanup failure was reported complete"
    }
    check(dispatch.deliver(null, false, close = true, cleanup = true) &&
        attempts.all { it == 2 }) { "failed cleanup resources were not retained for exact retry" }
    check(dispatch.deliver(null, false, close = true, cleanup = true) &&
        attempts.all { it == 2 }) { "successful cleanup resource was released more than once" }
    check(failures == listOf("media:IllegalStateException", "capability:IllegalStateException",
        "deadline:IllegalStateException", "reducer:IllegalStateException")) {
        "cleanup failure attribution lost resource ownership: $failures"
    }
}

private fun sessionDrainWaitsForConcurrentCleanupWithinOneBudget() {
    run {
        var samples = 0
        val outcomes = mutableListOf<String>()
        check(standardSourceCloseAndDrain(
            close = {},
            awaitCleanupComplete = { ++samples > 1 },
            transportDrain = { true },
            log = outcomes::add,
            timeoutMs = 1_000,
        )) { "cleanupBefore=false with final cleanup=true was rejected" }
        check(outcomes == listOf(
            "source session close outcome cleanupBefore=false transportDrain=true cleanupAfter=true",
        )) { "helper did not preserve before/after diagnostic ordering: $outcomes" }
    }

    fun dispatchWithMediaClose(closeMedia: () -> Unit) = StandardSourceSessionDispatch(
        {}, {}, closeMedia, {}, {}, { null }, { null })

    run {
        val started = CountDownLatch(1)
        val dispatch = dispatchWithMediaClose {
            started.countDown()
            Thread.sleep(60)
        }
        Thread({ dispatch.deliver(null, false, close = true, cleanup = true) },
            "session-concurrent-cleanup").apply { isDaemon = true; start() }
        check(started.await(1, TimeUnit.SECONDS)) { "concurrent cleanup did not start" }
        check(standardSourceCloseAndDrain(
            { dispatch.deliver(null, false, close = true, cleanup = true) },
            dispatch::awaitCleanupComplete,
            { true }, {}, 1_000,
        )) { "completed concurrent cleanup was reported pending" }
    }
    run {
        val started = CountDownLatch(1)
        val release = CountDownLatch(1)
        val dispatch = dispatchWithMediaClose {
            started.countDown()
            release.await()
        }
        Thread({ dispatch.deliver(null, false, close = true, cleanup = true) },
            "session-bounded-cleanup").apply { isDaemon = true; start() }
        check(started.await(1, TimeUnit.SECONDS)) { "bounded cleanup did not start" }
        check(!standardSourceCloseAndDrain(
            { dispatch.deliver(null, false, close = true, cleanup = true) },
            dispatch::awaitCleanupComplete,
            { true }, {}, 50,
        )) { "unfinished concurrent cleanup was reported drained" }
        release.countDown()
        check(dispatch.awaitCleanupComplete(1_000)) { "bounded cleanup never completed after release" }
    }
    run {
        val dispatch = dispatchWithMediaClose { error("synthetic media close failure") }
        check(!standardSourceCloseAndDrain(
            { dispatch.deliver(null, false, close = true, cleanup = true) },
            dispatch::awaitCleanupComplete,
            { true }, {}, 1_000,
        )) { "resource cleanup exception was reported drained" }
    }
}

private fun reentrantCleanupNeverHoldsTheDispatchLockAcrossPhysicalClose() {
    lateinit var dispatch: StandardSourceSessionDispatch
    val reentered = CountDownLatch(1)
    var mediaCloses = 0
    dispatch = StandardSourceSessionDispatch({}, {}, {
        mediaCloses += 1
        if (mediaCloses == 1) {
            Thread({
                check(!dispatch.deliver(null, false, close = true, cleanup = true))
                reentered.countDown()
            }, "session-cleanup-reentry").apply { isDaemon = true; start() }
            check(reentered.await(2, TimeUnit.SECONDS)) {
                "worker cleanup reentry blocked behind a physical close lock"
            }
            error("synthetic reentrant media close failure")
        }
    }, {}, {}, { null }, { null })
    check(!dispatch.deliver(null, false, close = true, cleanup = true))
    check(dispatch.deliver(null, false, close = true, cleanup = true)) {
        "reentrant cleanup did not become provably complete on retry"
    }
}

private fun synchronousObserverReentryNeverHoldsTheDispatchLockAcrossPhysicalClose() {
    lateinit var dispatch: StandardSourceSessionDispatch
    var closeObservedUnlockedDispatch = false
    val observer = {
        check(dispatch.deliver(null, false, close = true, cleanup = true))
    }
    dispatch = StandardSourceSessionDispatch({}, {}, {
        val probe = CountDownLatch(1)
        Thread({
            dispatch.cleanupComplete()
            probe.countDown()
        }, "session-observer-lock-probe").apply { isDaemon = true; start() }
        closeObservedUnlockedDispatch = probe.await(250, TimeUnit.MILLISECONDS)
    }, {}, {}, { null }, { observer })
    check(dispatch.deliver(null, true, close = false, cleanup = false))
    check(closeObservedUnlockedDispatch) {
        "synchronous keyframe observer reentry held deliveryLock across physical cleanup"
    }
}

private fun synchronousObserverReentryPreservesFifoDedupAndExactCounts() {
    lateinit var dispatch: StandardSourceSessionDispatch
    val observerEvents = mutableListOf<String>()
    var keyframes = 0
    var reentered = false
    var cleanupObservedUnlockedDispatch = false
    fun published(revision: Long) = StandardSourcePublishedSnapshot(revision,
        StandardSourceSessionSnapshot(revision, StandardSourceSessionPhase.Ready, "peer", 2, null))
    dispatch = StandardSourceSessionDispatch({}, {}, {
        val probe = CountDownLatch(1)
        Thread({ dispatch.cleanupComplete(); probe.countDown() },
            "session-observer-fifo-lock-probe").apply { isDaemon = true; start() }
        cleanupObservedUnlockedDispatch = probe.await(250, TimeUnit.MILLISECONDS)
    }, {}, {}, { { snapshot ->
        observerEvents += "snapshot-${snapshot.generation}"
        if (snapshot.generation == 1L && !reentered) {
            reentered = true
            check(dispatch.deliver(published(2), true, close = false, cleanup = true))
        }
    } }, { { observerEvents += "keyframe-${++keyframes}" } })
    check(dispatch.deliver(published(1), true, close = false, cleanup = false))
    check(dispatch.deliver(published(1), true, close = false, cleanup = false))
    check(dispatch.deliver(published(2), false, close = false, cleanup = false))
    check(dispatch.deliver(published(3), true, close = false, cleanup = false))
    check(observerEvents == listOf("snapshot-1", "keyframe-1", "snapshot-2",
        "keyframe-2", "keyframe-3", "snapshot-3", "keyframe-4")) {
        "synchronous observer FIFO/dedup mismatch: $observerEvents"
    }
    check(observerEvents.count { it.startsWith("snapshot-") } == 3 && keyframes == 4 &&
        cleanupObservedUnlockedDispatch) {
        "observer exact counts or out-of-lock physical cleanup proof failed"
    }
}

private fun sessionConstructionIsTransactionalBeforeAndBetweenNativeOwners() {
    var reducerCalls = 0
    val cryptoFailure = object : StandardSourceAuthCrypto by AndroidStandardSourceAuthCrypto {
        override fun newEnrollmentKeyPair(): Pair<ByteArray, ByteArray> = error("crypto")
    }
    check(runCatching { StandardSourceSessionDriver("construction-source", "Construction",
        StandardSourceEndpoint("127.0.0.1", 9), ProductPolicy.sourceWorkspaceProfileV2,
        MemoryPairSecretStore(), crypto = cryptoFailure,
        reducerFactory = { reducerCalls += 1; error("must not acquire") }) }.isFailure &&
        reducerCalls == 0) { "crypto failure happened after native session acquisition" }

    lateinit var reducer: SessionReducer
    check(runCatching { StandardSourceSessionDriver("construction-source", "Construction",
        StandardSourceEndpoint("127.0.0.1", 9), ProductPolicy.sourceWorkspaceProfileV2,
        MemoryPairSecretStore(), reducerFactory = {
            SessionReducer("construction-source".toByteArray(), false,
                SessionReducerSide.Initiator, SessionReducerMediaRole.Host).also { reducer = it }
        }, deadlineFactory = { error("deadline construction") }) }.isFailure)
    check(runCatching(reducer::snapshot).isFailure) {
        "deadline construction failure leaked the already-acquired Rust session reducer"
    }

    var allowCallbackCleanup = false
    var callbackTransportCloses = 0
    lateinit var callbackReducer: SessionReducer
    val callbackTransport = object : StandardSourceDialTransport {
        override var onConnected: (() -> Unit)? = null
        override var onBytes: ((ByteArray) -> Unit)?
            get() = null
            set(_) { error("synthetic callback registration failure") }
        override var onClosed: (() -> Unit)? = null
        override var onFailure: ((String) -> Unit)? = null
        override fun connect(endpoint: StandardSourceEndpoint) = Unit
        override fun trySend(bytes: ByteArray) = false
        override fun close() {
            callbackTransportCloses += 1
            if (!allowCallbackCleanup) error("synthetic callback transport close failure")
        }
    }
    check(runCatching { StandardSourceSessionDriver("callback-source", "Callback",
        StandardSourceEndpoint("127.0.0.1", 9), ProductPolicy.sourceWorkspaceProfileV2,
        MemoryPairSecretStore(), transport = callbackTransport, reducerFactory = {
            SessionReducer("callback-source".toByteArray(), false,
                SessionReducerSide.Initiator, SessionReducerMediaRole.Host,
                freeHandle = { handle ->
                    if (!allowCallbackCleanup) error("synthetic callback reducer free failure")
                    SessionNative.nativeFree(handle)
                }).also { callbackReducer = it }
        }) }.isFailure)
    check(StandardSourceRecoveryDrain.hasOwner() &&
        runCatching(callbackReducer::snapshot).isSuccess) {
        "callback registration rollback lost its incomplete Session transaction"
    }
    val callbackContender = sessionConstructionContenderForTesting()
    check(!StandardSourceRecoveryDrain.claim(callbackContender)) {
        "callback registration quarantine admitted a new process recovery owner"
    }
    allowCallbackCleanup = true
    awaitSource("callback registration quarantine did not drain the exact transaction") {
        !StandardSourceRecoveryDrain.hasOwner()
    }
    check(callbackTransportCloses >= 2 && runCatching(callbackReducer::snapshot).isFailure)
    check(StandardSourceRecoveryDrain.claim(callbackContender) && callbackContender.stopAndDrain())
    StandardSourceRecoveryDrain.releaseLease(callbackContender)

    var allowValidationFree = false
    lateinit var validationReducer: SessionReducer
    check(runCatching { standardSourceAcquireSessionRuntime({
        SessionReducer("validation-quarantine".toByteArray(), false,
            SessionReducerSide.Initiator, SessionReducerMediaRole.Host, freeHandle = { handle ->
                if (!allowValidationFree) error("synthetic generation validation free failure")
                SessionNative.nativeFree(handle)
            }).also { validationReducer = it }
    }, ::StandardSourceSessionDeadlineOwner,
        validateReducer = SessionReducer::close) }.isFailure)
    check(StandardSourceRecoveryDrain.retainedConstructionForTesting(validationReducer)) {
        "throwing reducer generation validation lost its exact native reducer"
    }
    allowValidationFree = true
    awaitSource("generation-validation quarantine did not retry the exact reducer") {
        !StandardSourceRecoveryDrain.retainedConstructionForTesting(validationReducer)
    }

    var allowFree = false
    lateinit var retained: SessionReducer
    check(runCatching { standardSourceAcquireSessionRuntime({
        SessionReducer("quarantine".toByteArray(), false, SessionReducerSide.Initiator,
            SessionReducerMediaRole.Host, freeHandle = { handle ->
                if (!allowFree) error("synthetic rollback free failure")
                SessionNative.nativeFree(handle)
            }).also { retained = it }
    }, { error("deadline construction after retained reducer") }) }.isFailure)
    check(StandardSourceRecoveryDrain.retainedConstructionForTesting(retained)) {
        "failed Session constructor rollback discarded its exact reducer"
    }
    allowFree = true
    awaitSource("Session constructor quarantine did not retry the exact reducer") {
        !StandardSourceRecoveryDrain.retainedConstructionForTesting(retained)
    }
    check(runCatching(retained::snapshot).isFailure)

    var allowAll = false
    var reducerCloses = 0; var deadlineCloses = 0
    lateinit var allReducer: SessionReducer
    lateinit var allDeadline: StandardSourceSessionDeadlineOwner
    check(runCatching { standardSourceAcquireSessionRuntime(
        { SessionReducer("all-quarantine".toByteArray(), false,
            SessionReducerSide.Initiator, SessionReducerMediaRole.Host).also {
            allReducer = it
        } },
        { StandardSourceSessionDeadlineOwner().also { allDeadline = it } },
        closeReducer = { reducerCloses += 1; if (!allowAll) error("reducer close"); it.close() },
        closeDeadline = { deadlineCloses += 1; if (!allowAll) error("deadline close"); it.close() },
        publish = { _, _ -> error("post-acquisition publication failure") },
    ) }.isFailure)
    check(listOf(allReducer, allDeadline).all {
        StandardSourceRecoveryDrain.retainedConstructionForTesting(it)
    }) { "Session constructor rollback did not quarantine every exact owner" }
    allowAll = true
    awaitSource("Session constructor quarantine did not drain every exact owner") {
        listOf(allReducer, allDeadline).none {
            StandardSourceRecoveryDrain.retainedConstructionForTesting(it)
        }
    }
    check(reducerCloses >= 2 && deadlineCloses >= 2 &&
        runCatching(allReducer::snapshot).isFailure && allDeadline.scheduler.isShutdown)
}
