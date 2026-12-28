package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameCodec
import com.superconnect.protocol.FrameDecoder
import com.superconnect.protocol.VideoFrameMeta

private fun geometryFrame(channel: Int, flags: Int, payload: ByteArray): ByteArray =
    FrameCodec.encode(channel, flags, payload)

private class RecoveryTestExecutor : StandardSourceRecoveryExecutor {
    private data class Timed(val delay: Long, val action: () -> Unit, var cancelled: Boolean = false)
    private val queue = ArrayDeque<() -> Unit>()
    private val timed = mutableListOf<Timed>()
    private var running = false
    private var closed = false

    override fun execute(action: () -> Unit) {
        check(!closed)
        queue += action
        if (running) return
        running = true
        try { while (queue.isNotEmpty()) queue.removeFirst().invoke() } finally { running = false }
    }
    override fun schedule(delayMs: Long, action: () -> Unit): StandardSourceRecoveryTask {
        val task = Timed(delayMs, action)
        timed += task
        return StandardSourceRecoveryTask { task.cancelled = true }
    }
    fun fire(delayMs: Long) {
        val task = timed.firstOrNull { !it.cancelled && it.delay == delayMs }
            ?: error("no live timer for $delayMs ms")
        task.cancelled = true
        execute(task.action)
    }
    fun queuedCallback(delayMs: Long): () -> Unit =
        timed.single { !it.cancelled && it.delay == delayMs }.action
    fun live(delayMs: Long): Int = timed.count { !it.cancelled && it.delay == delayMs }
    override fun drainAndClose(timeoutMs: Long): Boolean { closed = true; return !running }
    override fun close() { closed = true }
}

private class ThrowingCancellationExecutor(
    private val failuresFor: (Long) -> Int,
) : StandardSourceRecoveryExecutor {
    private data class Timed(
        val delay: Long,
        val action: () -> Unit,
        var attempts: Int = 0,
        var fired: Boolean = false,
    )
    private val timed = mutableListOf<Timed>()
    override fun execute(action: () -> Unit) = action()
    override fun schedule(delayMs: Long, action: () -> Unit): StandardSourceRecoveryTask {
        val timedTask = Timed(delayMs, action).also(timed::add)
        return StandardSourceRecoveryTask {
            timedTask.attempts += 1
            if (timedTask.attempts <= failuresFor(delayMs)) {
                error("synthetic $delayMs ms cancellation failure")
            }
        }
    }
    fun fire(delayMs: Long) {
        val task = timed.firstOrNull { !it.fired && it.delay == delayMs }
            ?: error("no live timer for $delayMs ms")
        task.fired = true
        execute(task.action)
    }
    fun attempts(delayMs: Long): Int = timed.filter { it.delay == delayMs }.sumOf { it.attempts }
    fun totalAttempts(): Int = timed.sumOf { it.attempts }
    override fun drainAndClose(timeoutMs: Long) = true
    override fun close() = Unit
}

private class RecoveryTestTransport : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null
    override fun connect(endpoint: StandardSourceEndpoint) = Unit
    override fun trySend(bytes: ByteArray) = true
    override fun close() = Unit
}

private class RecoveryTestPlatform(private val throwOnStart: Boolean = false) : StandardSourceConnectionPlatform {
    private var value = StandardSourcePathObservation(11, "wifi-a", 21, "default-a")
    private var observer: ((StandardSourcePathObservation) -> Unit)? = null
    var closed = 0
    var routeCurrentOverride: (() -> Boolean)? = null
    lateinit var lastAuthority: StandardSourceRouteAuthority
    override fun start(observer: (StandardSourcePathObservation) -> Unit) {
        this.observer = observer
        if (throwOnStart) error("synthetic platform start failure")
        observer(value)
    }
    fun emit(next: StandardSourcePathObservation) { value = next; observer?.invoke(next) }
    override fun observation() = value
    override fun discoveryFingerprint() = value.toString()
    override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport? {
        val identity = if (defaultRoute) value.defaultIdentity else value.preferredIdentity
        val fingerprint = if (defaultRoute) value.defaultFingerprint else value.preferredFingerprint
        val capturedIdentity = identity ?: return null
        val capturedFingerprint = fingerprint ?: return null
        val remainsCurrent = {
            routeCurrentOverride?.invoke() ?: run {
                val now = value
                if (defaultRoute) now.defaultIdentity == capturedIdentity &&
                    now.defaultFingerprint == capturedFingerprint else
                    now.preferredIdentity == capturedIdentity &&
                        now.preferredFingerprint == capturedFingerprint
            }
        }
        lastAuthority = StandardSourceRouteAuthority(remainsCurrent)
        return StandardSourceRouteTransport(
            if (defaultRoute) StandardSourceDialRouteKind.Default else StandardSourceDialRouteKind.Preferred,
            capturedIdentity, capturedFingerprint, RecoveryTestTransport(),
            remainsCurrent,
            lastAuthority,
        )
    }
    override fun close() { observer = null; closed += 1 }
}

private class RecoveryTestSession(
    private val reducerGeneration: Long,
    private val peer: String,
    private val readyOnStart: Boolean,
    private val throwOnClose: Boolean = false,
    closeFailures: Int = 0,
    private val throwOnSnapshot: Boolean = false,
    callbackDetachFailures: Int = 0,
) : StandardSourceRecoverySession {
    private var remainingCallbackDetachFailures = callbackDetachFailures
    override var onSnapshot: ((StandardSourceSessionSnapshot) -> Unit)? = null
        set(value) { failCallbackDetach(value); field = value; if (value != null) lastSnapshot = value }
    override var onKeyframeRequested: (() -> Unit)? = null
        set(value) { failCallbackDetach(value); field = value; if (value != null) lastKeyframe = value }
    override var onPong: ((Long) -> Unit)? = null
        set(value) { failCallbackDetach(value); field = value; if (value != null) lastPong = value }
    override var onMediaSubmitted: (() -> Unit)? = null
        set(value) { failCallbackDetach(value); field = value; if (value != null) lastMediaSubmitted = value }
    private var lastSnapshot: ((StandardSourceSessionSnapshot) -> Unit)? = null
    private var lastKeyframe: (() -> Unit)? = null
    private var lastPong: ((Long) -> Unit)? = null
    private var lastMediaSubmitted: (() -> Unit)? = null
    private var current = snapshot(StandardSourceSessionPhase.Idle)
    var closed = 0
    var heartbeat = mutableListOf<Long>()
    var mediaEpochs = mutableListOf<Long>()
    @Volatile var configured: (() -> Unit)? = null
    var mediaActivity: StandardSourceMediaLedgerSnapshot? = null
    override fun mediaActivitySnapshot(): StandardSourceMediaLedgerSnapshot? = mediaActivity
    var submitted = 0
    var evidenceHook: (() -> Unit)? = null
    var remainingCloseFailures = closeFailures
    private fun failCallbackDetach(value: Any?) {
        if (value == null && remainingCallbackDetachFailures > 0) {
            remainingCallbackDetachFailures -= 1
            error("synthetic callback detach failure")
        }
    }

    override fun start() {
        current = snapshot(StandardSourceSessionPhase.Dialing)
        onSnapshot?.invoke(current)
        if (readyOnStart) ready()
    }
    fun ready() { emit(StandardSourceSessionPhase.Ready) }
    fun streaming() { emit(StandardSourceSessionPhase.Streaming) }
    fun peerStopped() {
        current = snapshot(StandardSourceSessionPhase.Closed,
            StandardSourceSessionFailure.UserCancelled)
        onSnapshot?.invoke(current)
    }
    fun fail(value: StandardSourceSessionFailure) {
        current = snapshot(StandardSourceSessionPhase.Failed, value)
        onSnapshot?.invoke(current)
    }
    fun staleClosed() = lastSnapshot?.invoke(snapshot(StandardSourceSessionPhase.Closed))
    fun staleKeyframe() = lastKeyframe?.invoke()
    fun staleMediaSubmitted() = lastMediaSubmitted?.invoke()
    fun pong(value: Long, stale: Boolean = false) =
        (if (stale) lastPong else onPong)?.invoke(value)
    private fun emit(phase: StandardSourceSessionPhase) {
        current = snapshot(phase)
        onSnapshot?.invoke(current)
    }
    private fun snapshot(
        phase: StandardSourceSessionPhase,
        failure: StandardSourceSessionFailure? = null,
    ) = StandardSourceSessionSnapshot(
        reducerGeneration, phase, peer, 2, failure?.name,
        failureClass = failure,
    )
    override fun snapshot() = if (throwOnSnapshot) error("synthetic snapshot failure") else current
    override fun beginMedia(
        streamEpoch: Long,
        configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit,
    ): Boolean { mediaEpochs += streamEpoch; this.configured = configured; return true }
    var allowReplacement = false
    var replacementAttempts = 0
    var replacementResult = true
    override fun reconfigureMedia(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean {
        replacementAttempts++
        if (!allowReplacement) return false
        configured(replacementResult)
        return true
    }
    override fun resumeMedia(): Boolean = allowReplacement
    override fun submitMedia(accessUnit: StandardEncodedAccessUnit): Boolean {
        submitted += 1
        onMediaSubmitted?.invoke()
        check(accessUnit.release()) { "fixture accepted an already released AU" }
        return true
    }
    override fun sendHeartbeat(sequence: Long): Boolean { heartbeat += sequence; return true }
    override fun evidenceSnapshot(): StandardSourceEvidenceSnapshot? {
        evidenceHook?.invoke()
        val epoch = mediaEpochs.lastOrNull() ?: return null
        return StandardSourceEvidenceSnapshot(
            current,
            StandardSourceConnectionBinding("source", peer, "10.0.0.2", 8888),
            IntentV2InputPolicy.ViewOnly,
            "a".repeat(64),
            StandardSourceMediaLedgerSnapshot(true, false, epoch, 1, 1, 0, 0, 0),
        )
    }
    override fun close() {
        closed += 1
        lastSnapshot?.invoke(snapshot(StandardSourceSessionPhase.Closed))
        if (throwOnClose || remainingCloseFailures-- > 0) error("synthetic close failure")
    }
}

/** Exercises the production session media owner and writer behind route admission. */
private class GeometryRecoveryTestSession : StandardSourceRecoverySession {
    override var onSnapshot: ((StandardSourceSessionSnapshot) -> Unit)? = null
    override var onKeyframeRequested: (() -> Unit)? = null
    override var onPong: ((Long) -> Unit)? = null
    override var onMediaSubmitted: (() -> Unit)? = null
    private var current = snapshot(StandardSourceSessionPhase.Idle)
    private var writer: StandardSourceSessionMediaOwner? = null
    @Volatile var whileFramingVideo: (() -> Unit)? = null
    var rejectedResizes = 0
    var configured = false
    var closed = 0
    val epochs = mutableListOf<Long>()
    val configurations = java.util.Collections.synchronizedList(
        mutableListOf<Pair<Int, Int>>(),
    )
    val writes = java.util.Collections.synchronizedList(mutableListOf<ByteArray>())

    override fun start() {
        current = snapshot(StandardSourceSessionPhase.Dialing)
        onSnapshot?.invoke(current)
        current = snapshot(StandardSourceSessionPhase.Ready)
        onSnapshot?.invoke(current)
    }

    override fun snapshot() = current

    override fun beginMedia(
        streamEpoch: Long,
        configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit,
    ): Boolean {
        epochs += streamEpoch
        val created = StandardSourceSessionMediaOwner(
            send = { bytes ->
                val copy = bytes.copyOf()
                writes += copy
                val frame = FrameDecoder().let { decoder ->
                    try { decoder.push(bytes).singleOrNull() } finally { decoder.close() }
                }
                if (frame?.channel == Channel.CONTROL.value) {
                    VideoConfigWireNative.decode(frame.payload)?.let {
                        configurations += it.width to it.height
                    }
                }
                true
            },
            frame = { channel, flags, payload ->
                if (channel == Channel.VIDEO.value) whileFramingVideo?.invoke()
                geometryFrame(channel, flags, payload)
            },
            keyframe = { onKeyframeRequested?.invoke() },
            fatal = { reason, _ -> error("geometry session writer fatal: $reason") },
            submitted = { onMediaSubmitted?.invoke() },
        )
        writer = created
        val started = created.begin(streamEpoch, configuration) {
            this.configured = true
            configured()
        }
        if (!started) writer = null
        return started
    }

    override fun reconfigureMedia(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean = (writer?.reconfigure(configuration, configured) == true).also {
        if (!it) rejectedResizes++
    }

    override fun resumeMedia(): Boolean = writer?.resumeAfterReconfigure() == true

    override fun submitMedia(accessUnit: StandardEncodedAccessUnit): Boolean =
        writer?.offer(accessUnit) == true

    override fun sendHeartbeat(sequence: Long) = true

    override fun evidenceSnapshot(): StandardSourceEvidenceSnapshot? = null

    override fun close() {
        writer?.close()
        writer = null
        closed += 1
        onSnapshot?.invoke(snapshot(StandardSourceSessionPhase.Closed))
    }

    fun streaming() {
        current = snapshot(StandardSourceSessionPhase.Streaming)
        onSnapshot?.invoke(current)
    }

    fun fail() {
        current = snapshot(StandardSourceSessionPhase.Failed,
            StandardSourceSessionFailure.Network)
        onSnapshot?.invoke(current)
    }

    private fun snapshot(
        phase: StandardSourceSessionPhase,
        failureClass: StandardSourceSessionFailure? = null,
    ) = StandardSourceSessionSnapshot(
        generation = 7001,
        phase = phase,
        peerId = "geometry-peer",
        peerFrameMetaVersion = 2,
        failure = failureClass?.name,
        failureClass = failureClass,
    )
}

private data class OwnerHarness(
    val owner: StandardSourceConnectionRecoveryOwner,
    val executor: RecoveryTestExecutor,
    val platform: RecoveryTestPlatform,
    val sessions: MutableList<RecoveryTestSession>,
    val keyframes: MutableList<Long>,
)

private fun harness(
    ready: (Int) -> Boolean = { true },
    peer: (Int) -> String = { "peer-a" },
    closeThrows: (Int) -> Boolean = { false },
    closeFailures: (Int) -> Int = { 0 },
    heartbeatMs: Long = 50,
): OwnerHarness {
    val executor = RecoveryTestExecutor()
    val platform = RecoveryTestPlatform()
    val sessions = mutableListOf<RecoveryTestSession>()
    val keyframes = mutableListOf<Long>()
    val owner = StandardSourceConnectionRecoveryOwner(
        endpoint = StandardSourceEndpoint("10.0.0.2", 8888),
        platform = platform,
        createSession = {
            val index = sessions.size
            RecoveryTestSession(100 + index.toLong(), peer(index), ready(index),
                closeThrows(index), closeFailures(index))
                .also(sessions::add)
        },
        executor = executor,
        firstRequestId = 41,
        heartbeatIntervalMs = heartbeatMs,
        heartbeatTimeoutMs = 30,
        firstFrameTimeoutMs = 20,
        mediaProgressTimeoutMs = 40,
        mediaProgressGraceMs = 15,
    )
    owner.start()
    return OwnerHarness(owner, executor, platform, sessions, keyframes)
}

internal fun sessionConstructionContenderForTesting() = StandardSourceConnectionRecoveryOwner(
    StandardSourceEndpoint("10.0.0.102", 8888), RecoveryTestPlatform(),
    { RecoveryTestSession(2101, "peer", true) }, executor = RecoveryTestExecutor(),
    firstRequestId = 2101,
)

private val config = StandardSourceVideoConfiguration(640, 480, 30)
private fun idr(pts: Long, request: Long = 0) = StandardEncodedAccessUnit(
    byteArrayOf(0, 0, 0, 1, 0x65), true, pts, request,
)
private fun delta(pts: Long, request: Long) = StandardEncodedAccessUnit(
    byteArrayOf(0, 0, 0, 1, 0x41), false, pts, request,
)
private fun attachment(keyframes: MutableList<Long>, fatal: (String) -> Unit = { error(it) },
    prepare: (Long) -> Boolean = { true }, activate: (Long) -> Boolean = { true }) =
    StandardSourceMediaAttachment(config,
        { gate, complete -> complete(prepare(gate.token)) },
        { gate, complete -> complete(gate.activate { check(activate(gate.token)) }) },
        { keyframes += it.token }, {}, fatal)

private fun sameBindingGeometryReplacementReachesWriterTwice() {
    val executor = RecoveryTestExecutor()
    val platform = RecoveryTestPlatform()
    lateinit var session: GeometryRecoveryTestSession
    val sessions = mutableListOf<GeometryRecoveryTestSession>()
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.2", 8888), platform,
        { GeometryRecoveryTestSession().also { session = it; sessions += it } },
        executor = executor,
        firstRequestId = 6001,
        heartbeatIntervalMs = 500,
        heartbeatTimeoutMs = 300,
        firstFrameTimeoutMs = 200,
        mediaProgressTimeoutMs = 10_000,
        mediaProgressGraceMs = 1_000,
    )
    val gates = java.util.Collections.synchronizedList(mutableListOf<Long>())
    val initial = StandardSourceVideoConfiguration(640, 480, 30)
    lateinit var mediaAttachment: StandardSourceMediaAttachment
    owner.start()
    mediaAttachment = StandardSourceMediaAttachment(
        initial,
        { _, complete -> complete(true) },
        { gate, complete -> complete(gate.activate {}) },
        { gate -> gates += gate.token },
        { gate -> gate.cancel() },
        { error(it) },
        reconfigureEncoder = { gate, next, complete ->
            val active = gate.activate {}
            if (active) mediaAttachment.configuration = next
            complete(active)
        },
    )
    owner.attachMedia(mediaAttachment)
    fun await(label: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(2)
        while (!condition()) {
            check(System.nanoTime() < deadline) { "timed out waiting for $label" }
            Thread.sleep(2)
        }
    }
    fun configurations() = synchronized(session.configurations) {
        session.configurations.toList()
    }
    fun gateTokens() = synchronized(gates) { gates.toList() }
    try {
        await("initial video_config and encoder") {
            configurations() == listOf(640 to 480) && gateTokens().size == 1
        }
        val firstToken = gateTokens().single()
        check(owner.submitMedia(idr(1_000, firstToken)))
        session.streaming()

        val framing = java.util.concurrent.CountDownLatch(1)
        val release = java.util.concurrent.CountDownLatch(1)
        session.whileFramingVideo = {
            framing.countDown()
            check(release.await(3, java.util.concurrent.TimeUnit.SECONDS))
        }
        val oldFrame = java.util.concurrent.FutureTask {
            owner.submitMedia(delta(1_025, firstToken))
        }
        Thread(oldFrame, "test-encoder-output").start()
        try {
            check(framing.await(2, java.util.concurrent.TimeUnit.SECONDS))
            owner.reconfigureMedia(StandardSourceVideoConfiguration(800, 600, 30))
            check(session.rejectedResizes == 1 && gateTokens() == listOf(firstToken))
        } finally {
            session.whileFramingVideo = null
            release.countDown()
        }
        check(oldFrame.get(2, java.util.concurrent.TimeUnit.SECONDS))
        check(executor.live(25) == 1) { "rotation lost after concurrent VIDEO admission" }
        executor.fire(25)
        await("first same-binding replacement") {
            configurations() == listOf(640 to 480, 800 to 600) && gateTokens().size == 2
        }
        val secondToken = gateTokens()[1]
        check(secondToken != firstToken) { "first replacement reused the old encoder token" }
        val staleAfterFirstResize = idr(1_100, firstToken)
        check(!deliverStandardEncodedAccessUnit(staleAfterFirstResize, owner::submitMedia))
        check(owner.submitMedia(idr(1_200, secondToken)))

        owner.reconfigureMedia(StandardSourceVideoConfiguration(600, 800, 30))
        await("second same-binding replacement") {
            configurations() == listOf(640 to 480, 800 to 600, 600 to 800) &&
                gateTokens().size == 3
        }
        val thirdToken = gateTokens()[2]
        check(thirdToken != firstToken && thirdToken != secondToken) {
            "second replacement reused an earlier encoder token"
        }
        val staleAfterSecondResize = idr(1_300, secondToken)
        check(!deliverStandardEncodedAccessUnit(staleAfterSecondResize, owner::submitMedia))
        check(owner.submitMedia(idr(1_400, thirdToken)))
        check(session.epochs.size == 1) { "geometry resize created a new media epoch/session" }
        await("three physical video writes") {
            synchronized(session.writes) { session.writes.size >= 7 }
        }
        val videoFrames = synchronized(session.writes) { session.writes.toList() }.mapNotNull { bytes ->
            FrameDecoder().let { decoder ->
                try {
                    decoder.push(bytes).singleOrNull()?.takeIf {
                        it.channel == Channel.VIDEO.value
                    }
                } finally { decoder.close() }
            }
        }
        check(videoFrames.size == 4)
        videoFrames.forEach { frame ->
            checkNotNull(VideoFrameMeta.parse(frame.payload)).also {
                check(it.fields.streamEpoch == session.epochs.single())
            }
        }
        val oldSession = session
        val oldEpoch = oldSession.epochs.single()
        oldSession.fail()
        await("recovery with latest capture geometry") {
            sessions.size == 2 &&
                session !== oldSession &&
                synchronized(session.configurations) {
                    session.configurations.toList() == listOf(600 to 800)
                }
        }
        check(session.epochs.single() != oldEpoch) {
            "recovery did not create a new media epoch"
        }
        check(oldSession.closed == 1) { "geometry recovery did not drain the replaced session" }
        println("ok: VIDEO admission held during rotation retries exactly once and preserves the old frame")
        println("ok: owner/media-route/writer geometry replacement fences stale encoders twice")
    } finally {
        owner.close()
        check(session.closed == 1) { "same-binding geometry test closed more than one session" }
    }
}

private fun resizeRetriesOnlyUnadmittedCurrentGeometry() {
    val next = StandardSourceVideoConfiguration(480, 640, 30)
    fun started(failures: MutableList<String> = mutableListOf()): OwnerHarness {
        val h = harness(heartbeatMs = 5_000)
        h.owner.attachMedia(attachment(h.keyframes, failures::add).copy(
            reconfigureEncoder = { gate, _, done -> done(gate.activate {}) },
        ))
        h.sessions.single().configured!!.invoke()
        return h
    }
    val latest = started()
    val session = latest.sessions.single()
    latest.owner.reconfigureMedia(next)
    val superseded = latest.executor.queuedCallback(25)
    latest.owner.reconfigureMedia(config)
    check(latest.executor.live(25) == 0)
    superseded()
    check(session.replacementAttempts == 1 && latest.keyframes.size == 1)
    latest.owner.reconfigureMedia(next)
    val pending = latest.executor.queuedCallback(25)
    session.allowReplacement = true
    superseded()
    check(session.replacementAttempts == 2 && latest.executor.live(25) == 1)
    latest.executor.fire(25)
    pending()
    check(session.replacementAttempts == 3 && latest.keyframes.size == 2)
    check(session.mediaEpochs.size == 1)
    latest.owner.close()

    val stopped = started()
    val old = stopped.sessions.single()
    stopped.owner.reconfigureMedia(next)
    val late = stopped.executor.queuedCallback(25)
    stopped.owner.close()
    late()
    check(old.replacementAttempts == 1 && stopped.executor.live(25) == 0)

    val reconnected = started()
    reconnected.owner.reconfigureMedia(next)
    val stale = reconnected.executor.queuedCallback(25)
    reconnected.sessions.single().fail(StandardSourceSessionFailure.Network)
    val fresh = reconnected.sessions[1]
    fresh.configured!!.invoke()
    stale()
    check(fresh.replacementAttempts == 0 && reconnected.executor.live(25) == 0)
    reconnected.owner.close()

    val rejected = mutableListOf<String>()
    val exhausted = started(rejected)
    exhausted.owner.reconfigureMedia(next)
    for (delay in listOf(25L, 50L, 100L, 200L, 400L, 800L)) {
        check(rejected.isEmpty())
        exhausted.executor.fire(delay)
    }
    check(exhausted.sessions.single().replacementAttempts == 7)
    check(rejected.single().contains("not admitted"))
    check(exhausted.keyframes.size == 1 && exhausted.executor.live(800) == 0)
    exhausted.owner.close()

    val errors = mutableListOf<String>()
    val failed = started(errors)
    failed.sessions.single().apply { allowReplacement = true; replacementResult = false }
    failed.owner.reconfigureMedia(next)
    check(errors.single().contains("video_config update failed"))
    check(failed.executor.live(25) == 0 && failed.sessions.single().replacementAttempts == 1)
    failed.owner.close()
    println("ok: resize retries bounded, latest-only and fenced against Stop, reconnect and write failure")
}

private fun recoveryPreservesMediaOwnerAndFencesOldCallbacks() {
    val h = harness()
    check(h.owner.snapshot().phase == StandardSourceRecoveryPhase.Ready)
    val activated = mutableListOf<Long>()
    h.owner.attachMedia(attachment(h.keyframes, activate = { activated += it; true }))
    val first = h.sessions.single()
    val firstEpoch = first.mediaEpochs.single()
    val detached = idr(1_000)
    check(!deliverStandardEncodedAccessUnit(detached, h.owner::submitMedia) &&
        detached.isReleased && detached.bytes.all { it == 0.toByte() }) {
        "detached route retained an AU before fresh video_config"
    }
    first.configured?.invoke()
    check(activated.size == 1 && h.keyframes.size == 1)
    check(!h.owner.submitMedia(idr(2_000))) { "pre-request IDR crossed encoder fence" }
    check(!h.owner.submitMedia(delta(2_100, h.keyframes.last()))) {
        "post-request delta started a fresh stream before IDR"
    }
    check(h.owner.submitMedia(idr(2_200, h.keyframes.last())) && first.submitted == 1)
    first.streaming()
    check(h.owner.snapshot().phase == StandardSourceRecoveryPhase.Streaming)

    first.fail(StandardSourceSessionFailure.Network)
    check(first.closed == 1)
    check(h.sessions.size == 2) { "recoverable close did not create fresh Ready session" }
    val second = h.sessions[1]
    check(second.mediaEpochs.single() != firstEpoch) { "recovery reused stream epoch" }
    check(h.owner.snapshot().phase == StandardSourceRecoveryPhase.Ready)
    first.staleClosed()
    first.staleKeyframe()
    check(h.sessions.size == 2 && h.keyframes.size == 1) {
        "intentional close or old keyframe callback crossed binding fence"
    }
    check(!h.owner.submitMedia(idr(3_000))) { "old AU route remained active during config gap" }
    second.configured?.invoke()
    check(activated.size == 2 && h.keyframes.size == 2) {
        "recovery failed to activate a fresh encoder generation/request IDR"
    }
    check(!h.owner.submitMedia(idr(4_000, h.keyframes.first()))) {
        "delayed pre-activation IDR with a newer PTS crossed the fresh request fence"
    }
    check(h.owner.submitMedia(idr(5_000, h.keyframes.last())))
    second.streaming()
    check(h.owner.evidenceSnapshot() != null)
    h.owner.close()
    check(h.platform.closed == 1)
}

private fun repeatedRediscoveryConsumesOneRetryAtATime() {
    val h = harness(ready = { false })
    h.platform.emit(StandardSourcePathObservation(11, "wifi-a", null, null))
    val initialSessions = h.sessions.size
    check(initialSessions > 0)
    val delays = listOf(250L, 500L, 1_000L, 2_000L, 5_000L, 10_000L)
    for ((index, delay) in (delays + 10_000L).withIndex()) {
        check(h.sessions.size == initialSessions + index)
        h.sessions.last().fail(StandardSourceSessionFailure.Network)
        check(h.executor.live(delay) == 1 && delays.sumOf { h.executor.live(it) } == 1) {
            "exactly one current retry must be armed at $delay ms"
        }
        h.executor.fire(delay)
        check(delays.all { h.executor.live(it) == 0 }) {
            "a synchronous endpoint must cancel the speculative next timer"
        }
    }
    h.owner.close()
}

private fun sameEndpointBackoffAndHeartbeatAreFenced() {
    val h = harness(ready = { it == 0 || it >= 2 })
    h.platform.emit(StandardSourcePathObservation(11, "wifi-a", null, null))
    val first = h.sessions[0]
    first.fail(StandardSourceSessionFailure.Network)
    check(h.sessions.size == 2)
    h.sessions[1].fail(StandardSourceSessionFailure.Network)
    check(h.sessions.size == 2) { "same endpoint redial bypassed Rust backoff" }
    check(h.executor.live(250) == 1)
    h.executor.fire(250)
    check(h.sessions.size == 3) { "Rust retry timer did not permit fresh dial" }
    val third = h.sessions[2]
    h.owner.attachMedia(attachment(h.keyframes))
    third.configured?.invoke(); third.streaming()
    h.executor.fire(50)
    val sequence = third.heartbeat.single()
    third.pong(sequence - 1)
    h.executor.fire(30)
    check(third.closed == 1 && h.sessions.size == 4) {
        "stale pong kept silent half-open session alive"
    }
    third.pong(sequence, stale = true)
    check(h.sessions.size == 4) { "old pong affected replacement session" }
    h.owner.close()
}

private fun canonicalByeIsTerminalButEofRecovers() {
    val bye = harness()
    val terminal = mutableListOf<StandardSourceRecoverySnapshot>()
    bye.owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminal += it }
    bye.sessions.single().peerStopped()
    check(bye.owner.snapshot().phase == StandardSourceRecoveryPhase.Terminal) {
        "peer BYE was treated as a recoverable source disconnect"
    }
    check(terminal.singleOrNull()?.terminalReason == StandardSourceConnectionTerminal.UserCancelled &&
        terminal.single().toWorkspaceConnectionState() == StandardSourceConnectionState.Closed) {
        "peer BYE published an untyped failed Terminal before its normal-Stop reason"
    }
    check(bye.owner.snapshot().terminalReason == StandardSourceConnectionTerminal.UserCancelled &&
        bye.owner.snapshot().toWorkspaceConnectionState() == StandardSourceConnectionState.Closed) {
        "peer BYE lost its typed normal-Stop workspace projection"
    }
    check(bye.sessions.size == 1) { "peer BYE unexpectedly redialed the source" }
    bye.owner.close()

    val eof = harness()
    eof.sessions.single().staleClosed()
    check(eof.sessions.size == 2 && eof.owner.snapshot().phase == StandardSourceRecoveryPhase.Ready) {
        "ordinary source EOF lost the existing NetworkDown recovery path"
    }
    eof.owner.close()
}

private fun identityEvidenceAndTerminalDrainFailClosed() {
    val changed = harness(peer = { if (it == 0) "peer-a" else "peer-b" })
    changed.sessions[0].fail(StandardSourceSessionFailure.Network)
    check(changed.owner.snapshot().phase == StandardSourceRecoveryPhase.Terminal)
    check(changed.sessions[1].closed == 1) { "identity migration remained attached" }
    changed.owner.close()

    val evidence = harness()
    val requests = mutableListOf<Long>()
    evidence.owner.attachMedia(attachment(requests))
    val active = evidence.sessions[0]
    active.configured?.invoke()
    check(evidence.owner.submitMedia(idr(1_000, requests.single())))
    active.streaming()
    active.evidenceHook = { active.fail(StandardSourceSessionFailure.Network) }
    check(evidence.owner.evidenceSnapshot() == null) {
        "evidence spliced old ledger onto replacement binding"
    }
    evidence.owner.close()

    val failing = harness(closeThrows = { true })
    check(!failing.owner.stopAndDrain()) { "teardown exception was reported as drained" }
}

private fun teardownAdmissionRevokesEvidenceBeforeFirstExternalMutation() {
    val h = harness()
    val keyframes = mutableListOf<Long>()
    val teardownEntered = java.util.concurrent.CountDownLatch(1)
    val releaseTeardown = java.util.concurrent.CountDownLatch(1)
    h.owner.attachMedia(StandardSourceMediaAttachment(
        config,
        { _, complete -> complete(true) },
        { gate, complete -> complete(gate.activate {}) },
        { keyframes += it.token },
        {
            teardownEntered.countDown()
            check(releaseTeardown.await(2, java.util.concurrent.TimeUnit.SECONDS))
        },
        { error(it) },
    ))
    val session = h.sessions.single()
    session.configured?.invoke()
    check(h.owner.submitMedia(idr(2_201, keyframes.single())))
    session.streaming()
    check(h.owner.evidenceSnapshot() != null) { "fixture did not publish Streaming evidence" }
    var drained = false
    val stopped = java.util.concurrent.CountDownLatch(1)
    Thread({
        drained = h.owner.stopAndDrain()
        stopped.countDown()
    }, "evidence-teardown-pause").apply { isDaemon = true; start() }
    check(teardownEntered.await(2, java.util.concurrent.TimeUnit.SECONDS)) {
        "teardown did not reach the first external mutation"
    }
    check(h.owner.evidenceSnapshot() == null) {
        "teardown admission left the prior Streaming evidence binding eligible"
    }
    releaseTeardown.countDown()
    check(stopped.await(2, java.util.concurrent.TimeUnit.SECONDS) && drained)
}

private fun stopAdmissionRevokesEvidenceBeforeBlockedSerialExecutorRuns() {
    val executor = StandardSourceRecoverySerialExecutor()
    val platform = RecoveryTestPlatform()
    val sessions = java.util.concurrent.CopyOnWriteArrayList<RecoveryTestSession>()
    val keyframes = java.util.concurrent.CopyOnWriteArrayList<Long>()
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.105", 8888),
        platform,
        { RecoveryTestSession(2401, "peer-stop", true).also(sessions::add) },
        executor = executor,
        firstRequestId = 2401,
    )
    fun await(label: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(2)
        while (!condition()) {
            check(System.nanoTime() < deadline) { "timed out waiting for $label" }
            Thread.sleep(5)
        }
    }
    owner.start()
    await("real serial owner Ready") { owner.snapshot().phase == StandardSourceRecoveryPhase.Ready }
    owner.attachMedia(attachment(keyframes))
    await("media configuration callback") { sessions.single().configured != null }
    sessions.single().configured?.invoke()
    await("fresh keyframe request") { keyframes.size == 1 }
    check(owner.submitMedia(idr(2_401, keyframes.single())))
    sessions.single().streaming()
    await("Streaming evidence") { owner.evidenceSnapshot() != null }

    val executorBlocked = java.util.concurrent.CountDownLatch(1)
    val releaseExecutor = java.util.concurrent.CountDownLatch(1)
    executor.execute {
        executorBlocked.countDown()
        releaseExecutor.await()
    }
    check(executorBlocked.await(2, java.util.concurrent.TimeUnit.SECONDS))
    var drained = false
    val stopThread = Thread({ drained = owner.stopAndDrain(2_000) },
        "blocked-real-serial-stop").apply { isDaemon = true; start() }
    await("stop admission wait") {
        stopThread.state == Thread.State.TIMED_WAITING || stopThread.state == Thread.State.WAITING
    }
    check(owner.evidenceSnapshot() == null) {
        "stop admission left Streaming evidence eligible behind a blocked serial executor"
    }
    releaseExecutor.countDown()
    stopThread.join(2_000)
    check(!stopThread.isAlive && drained)
}

private fun routeRevokeInvalidatesTheFinalEvidenceVersionCommit() {
    val h = harness()
    val keyframes = mutableListOf<Long>()
    h.owner.attachMedia(attachment(keyframes))
    val session = h.sessions.single()
    session.configured?.invoke()
    check(h.owner.submitMedia(idr(2_402, keyframes.single())))
    session.streaming()
    check(h.owner.evidenceSnapshot() != null)

    val checks = java.util.concurrent.atomic.AtomicInteger(0)
    val finalCheckEntered = java.util.concurrent.CountDownLatch(1)
    val releaseFinalCheck = java.util.concurrent.CountDownLatch(1)
    h.platform.routeCurrentOverride = {
        if (checks.incrementAndGet() == 2) {
            finalCheckEntered.countDown()
            check(releaseFinalCheck.await(2, java.util.concurrent.TimeUnit.SECONDS))
        }
        true
    }
    var sampled: StandardSourceEvidenceSnapshot? = null
    val sampleThread = Thread({ sampled = h.owner.evidenceSnapshot() },
        "route-revoke-final-evidence-check").apply { isDaemon = true; start() }
    check(finalCheckEntered.await(2, java.util.concurrent.TimeUnit.SECONDS)) {
        "evidence sample did not pause at its final route check"
    }
    h.platform.lastAuthority.revoke()
    releaseFinalCheck.countDown()
    sampleThread.join(2_000)
    check(!sampleThread.isAlive && sampled == null) {
        "route revoke after the final route check returned stale Streaming evidence"
    }
    h.platform.routeCurrentOverride = null
    h.owner.close()
}

private data class BlockedEvidenceHarness(
    val owner: StandardSourceConnectionRecoveryOwner,
    val platform: RecoveryTestPlatform,
    val session: RecoveryTestSession,
    val releaseExecutor: java.util.concurrent.CountDownLatch,
)

private fun blockedRealSerialStreamingOwner(seed: Long): BlockedEvidenceHarness {
    val executor = StandardSourceRecoverySerialExecutor()
    val platform = RecoveryTestPlatform()
    val sessions = java.util.concurrent.CopyOnWriteArrayList<RecoveryTestSession>()
    val keyframes = java.util.concurrent.CopyOnWriteArrayList<Long>()
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.${seed % 200 + 20}", 8888), platform,
        { RecoveryTestSession(seed, "peer-$seed", true).also(sessions::add) },
        executor = executor, firstRequestId = seed,
    )
    fun await(label: String, condition: () -> Boolean) {
        val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(2)
        while (!condition()) {
            check(System.nanoTime() < deadline) { "timed out waiting for $label" }
            Thread.sleep(5)
        }
    }
    owner.start()
    await("Ready $seed") { owner.snapshot().phase == StandardSourceRecoveryPhase.Ready }
    owner.attachMedia(attachment(keyframes))
    await("configured $seed") { sessions.single().configured != null }
    sessions.single().configured?.invoke()
    await("keyframe $seed") { keyframes.size == 1 }
    check(owner.submitMedia(idr(seed, keyframes.single())))
    sessions.single().streaming()
    await("evidence $seed") { owner.evidenceSnapshot() != null }
    val entered = java.util.concurrent.CountDownLatch(1)
    val release = java.util.concurrent.CountDownLatch(1)
    executor.execute { entered.countDown(); release.await() }
    check(entered.await(2, java.util.concurrent.TimeUnit.SECONDS))
    return BlockedEvidenceHarness(owner, platform, sessions.single(), release)
}

private fun recoveryAdmissionRevokesEvidenceBeforeBlockedExecutorRuns() {
    val h = blockedRealSerialStreamingOwner(2501)
    h.session.fail(StandardSourceSessionFailure.Network)
    check(h.owner.evidenceSnapshot() == null) {
        "recovery admission left failed-session evidence eligible behind the executor"
    }
    h.releaseExecutor.countDown()
    check(h.owner.stopAndDrain(2_000))
}

private fun terminalAdmissionRevokesEvidenceBeforeBlockedExecutorRuns() {
    val h = blockedRealSerialStreamingOwner(2502)
    h.platform.emit(StandardSourcePathObservation(
        11, "wifi-a", 21, "default-a",
        terminalReason = StandardSourcePathTerminalReason.RouteDrainFailed,
    ))
    check(h.owner.evidenceSnapshot() == null) {
        "Terminal admission left Streaming evidence eligible behind the executor"
    }
    h.releaseExecutor.countDown()
    check(h.owner.stopAndDrain(2_000))
}

private fun pausedOldEvidencePublicationCannotUndoRevocation() {
    val state = StandardSourceRecoveryEvidenceState()
    val session = RecoveryTestSession(2601, "peer-old-admission", readyOnStart = true)
    session.start()
    check(session.beginMedia(2602, config) {})
    session.streaming()
    val authority = StandardSourceRouteAuthority()
    val oldAdmission = state.admit()
    val oldBinding = StandardSourceRecoveryEvidenceBinding(
        oldAdmission, session, 2603, 2601, 2602, { true }, authority,
    )
    state.publish(oldAdmission, oldBinding)
    check(state.snapshot() != null) { "fixture did not publish old binding evidence" }

    val oldSyncComputed = java.util.concurrent.CountDownLatch(1)
    val resumeOldSync = java.util.concurrent.CountDownLatch(1)
    val finished = java.util.concurrent.CountDownLatch(1)
    Thread({
        oldSyncComputed.countDown()
        check(resumeOldSync.await(2, java.util.concurrent.TimeUnit.SECONDS))
        state.publish(oldAdmission, oldBinding)
        finished.countDown()
    }, "paused-old-sync-evidence").apply { isDaemon = true; start() }
    check(oldSyncComputed.await(2, java.util.concurrent.TimeUnit.SECONDS))
    state.revoke()
    resumeOldSync.countDown()
    check(finished.await(2, java.util.concurrent.TimeUnit.SECONDS))
    check(state.snapshot() == null) {
        "paused old-binding syncEvidence republished after stop/recovery revoke"
    }

    val freshSession = RecoveryTestSession(2604, "peer-new-admission", readyOnStart = true)
    freshSession.start()
    check(freshSession.beginMedia(2605, config) {})
    freshSession.streaming()
    val freshAdmission = state.admit()
    state.publish(freshAdmission, StandardSourceRecoveryEvidenceBinding(
        freshAdmission, freshSession, 2606, 2604, 2605, { true }, StandardSourceRouteAuthority(),
    ))
    check(state.snapshot() != null) {
        "fresh fully-current binding did not receive a new evidence admission"
    }
    state.publish(oldAdmission, null)
    check(state.snapshot() != null) {
        "paused old-binding null publication cleared the fresh evidence admission"
    }
}

private fun callbackRegistrationFailureIsTypedTransactionalAndRetryable() {
    fun register(
        failFirst: Boolean,
        failSecond: Boolean,
        unregister: (String) -> Unit,
    ): Throwable? {
        val registrations = StandardSourceCallbackRegistrations(unregister)
        return runCatching {
            standardSourceRegisterPlatformCallbacks(
                registrations, "preferred", "default",
                { if (failFirst) error("preferred registration") },
                { if (failSecond) error("default registration") },
            )
        }.exceptionOrNull()
    }
    val firstUnregistered = mutableListOf<String>()
    check(register(true, false, firstUnregistered::add) is
        StandardSourcePathMonitorRegistrationException && firstUnregistered.isEmpty()) {
        "first callback registration failure was not typed or attempted phantom rollback"
    }
    val secondUnregistered = mutableListOf<String>()
    check(register(false, true, secondUnregistered::add) is
        StandardSourcePathMonitorRegistrationException && secondUnregistered == listOf("preferred")) {
        "second callback registration failure did not roll back the exact first callback"
    }

    var allowUnregister = false
    var unregisterAttempts = 0
    val registrations = StandardSourceCallbackRegistrations<String> {
        unregisterAttempts += 1
        if (!allowUnregister) error("synthetic unregister failure")
    }
    val platform = object : StandardSourceConnectionPlatform {
        override fun start(observer: (StandardSourcePathObservation) -> Unit) {
            standardSourceRegisterPlatformCallbacks(
                registrations, "preferred", "default", {}, { error("default registration") })
        }
        override fun observation() = StandardSourcePathObservation(null, null, null, null)
        override fun discoveryFingerprint() = "registration-failure"
        override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport? = null
        override fun close() = registrations.close()
    }
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.104", 8888), platform,
        { error("registration failure reached Session creation") },
        executor = RecoveryTestExecutor(), firstRequestId = 2301,
    )
    val terminals = mutableListOf<StandardSourceRecoverySnapshot>()
    owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminals += it }
    check(StandardSourceRecoveryDrain.claim(owner))
    owner.start()
    check(terminals.size == 1 && owner.snapshot().detail?.contains(
        "StandardSourcePathMonitorRegistrationException") == true) {
        "callback registration failure did not propagate as one typed RecoveryOwner Terminal"
    }
    check(!owner.stopAndDrain() && StandardSourceRecoveryDrain.isCurrent(owner)) {
        "failed callback unregister lost exact retry ownership or process lease"
    }
    val contender = sessionConstructionContenderForTesting()
    check(!StandardSourceRecoveryDrain.claim(contender)) {
        "failed callback unregister admitted a new process owner"
    }
    allowUnregister = true
    check(owner.stopAndDrain() && unregisterAttempts >= 3)
    StandardSourceRecoveryDrain.releaseLease(owner)
    check(StandardSourceRecoveryDrain.claim(contender) && contender.stopAndDrain())
    StandardSourceRecoveryDrain.releaseLease(contender)
}

private fun routeSwapAndRollingMediaLivenessAreFenced() {
    val route = harness(ready = { false })
    val staleRouteSession = route.sessions.single()
    route.platform.emit(StandardSourcePathObservation(12, "wifi-b", 21, "default-a"))
    staleRouteSession.ready()
    check(route.owner.snapshot().phase != StandardSourceRecoveryPhase.Ready ||
        route.owner.snapshot().session?.generation != staleRouteSession.snapshot().generation) {
        "session became Ready after its captured route changed"
    }
    route.owner.close()

    val h = harness()
    val fatals = mutableListOf<String>()
    h.owner.attachMedia(attachment(h.keyframes, fatals::add))
    val first = h.sessions.single()
    first.configured?.invoke()
    check(h.owner.submitMedia(idr(2_000, h.keyframes.single())))
    first.streaming()
    first.streaming(); first.streaming()
    h.executor.fire(40)
    check(h.keyframes.size == 2) { "media inactivity did not request one recovery IDR" }
    h.executor.fire(15)
    check(fatals.single().contains("no media")) {
        "live TCP kept a frozen encoder session Streaming"
    }
    h.owner.close()

    val fenced = harness()
    val fencedFatals = mutableListOf<String>()
    fenced.owner.attachMedia(attachment(fenced.keyframes, fencedFatals::add))
    val old = fenced.sessions[0]
    old.configured?.invoke(); old.streaming()
    old.fail(StandardSourceSessionFailure.Network)
    val fresh = fenced.sessions[1]
    fresh.configured?.invoke(); fresh.streaming()
    old.staleMediaSubmitted()
    fenced.executor.fire(40); fenced.executor.fire(15)
    check(fencedFatals.size == 1) { "stale epoch progress kept replacement media alive" }
    fenced.owner.close()
}

private fun aQuietSurfaceSurvivesWithoutInventingProgress() {
    val h = harness()
    val fatal = mutableListOf<String>()
    lateinit var active: StandardSourceEncoderGenerationGate
    h.owner.attachMedia(attachment(h.keyframes, fatal::add).copy(
        activateEncoder = { gate, done -> active = gate; done(gate.activate {}) },
        reconfigureEncoder = { gate, _, done -> active = gate; done(gate.activate {}) },
    ))
    val session = h.sessions.single()
    session.configured?.invoke()
    fun encode(pts: Long) {
        active.activity.output(deliverStandardEncodedAccessUnit(
            idr(pts, active.token), h.owner::submitMedia))
        val written = session.submitted.toLong()
        session.mediaActivity = StandardSourceMediaLedgerSnapshot(
            true, false, session.mediaEpochs.single(), written, written, 0, 0, 0)
    }
    encode(2_000)
    session.streaming()
    repeat(4) {
        h.executor.fire(40)
        active.activity.emptyPoll()
        h.executor.fire(15)
    }
    check(session.submitted == 1 && fatal.isEmpty() && h.executor.live(40) == 1)
    h.executor.fire(40)
    val expired = h.executor.queuedCallback(15)
    encode(3_000)
    expired()
    check(fatal.isEmpty() && session.submitted == 2 && h.executor.live(40) == 1) {
        "a cancelled grace callback terminated resumed video"
    }
    h.executor.fire(40)
    val resized = h.executor.queuedCallback(15)
    val previous = active
    session.allowReplacement = true
    h.owner.reconfigureMedia(StandardSourceVideoConfiguration(480, 640, 30))
    check(previous !== active && !previous.isCurrent() && session.mediaEpochs.size == 1)
    resized()
    check(fatal.isEmpty() && h.executor.live(40) == 1) {
        "grace from an old Surface terminated the new generation before its first output"
    }
    encode(3_500)
    h.executor.fire(40)
    val stopped = h.executor.queuedCallback(15)
    h.owner.close()
    active.activity.emptyPoll()
    stopped()
    val late = idr(4_000, active.token)
    check(!deliverStandardEncodedAccessUnit(late, h.owner::submitMedia))
    check(late.isReleased && session.submitted == 3 && fatal.isEmpty() && !active.isCurrent()) {
        "stopped generation published a delayed access unit or a stale watchdog callback"
    }
}

private fun quietSurfaceStillFailsOnMissingProgressEvidence() {
    val first = harness()
    val startup = mutableListOf<String>()
    first.owner.attachMedia(attachment(first.keyframes, startup::add))
    first.sessions.single().configured?.invoke()
    first.executor.fire(20)
    first.executor.fire(20)
    check(startup.single().contains("no IDR"))
    first.owner.close()

    fun probe(change: (RecoveryTestSession, StandardSourceEncoderGenerationGate) -> Unit) {
        val h = harness()
        val fatal = mutableListOf<String>()
        lateinit var active: StandardSourceEncoderGenerationGate
        h.owner.attachMedia(attachment(h.keyframes, fatal::add).copy(
            activateEncoder = { gate, done -> active = gate; done(gate.activate {}) },
        ))
        val session = h.sessions.single()
        session.configured?.invoke()
        active.activity.output(deliverStandardEncodedAccessUnit(
            idr(5_000, active.token), h.owner::submitMedia))
        session.mediaActivity = StandardSourceMediaLedgerSnapshot(
            true, false, session.mediaEpochs.single(), 1, 1, 0, 0, 0)
        session.streaming()
        active.activity.emptyPoll()
        h.executor.fire(40)
        change(session, active)
        h.executor.fire(15)
        check(fatal.single().contains("no media"))
        h.owner.close()
    }
    probe { _, _ -> } // Worker stopped returning from dequeue.
    probe { _, gate -> gate.activity.emptyPoll(); gate.activity.output(false) }
    probe { s, gate ->
        gate.activity.emptyPoll()
        s.mediaActivity = checkNotNull(s.mediaActivity).copy(encoded = 2, pending = 1)
    }
    probe { s, gate ->
        gate.activity.emptyPoll()
        s.mediaActivity = checkNotNull(s.mediaActivity).copy(faulted = true)
    }
    probe { s, gate ->
        gate.activity.emptyPoll()
        s.mediaActivity = checkNotNull(s.mediaActivity).copy(streamEpoch = s.mediaEpochs.single() + 1)
    }
}

private fun executorDrainFailureIsNeverForgotten() {
    class RetryingExecutor : StandardSourceRecoveryExecutor {
        var attempts = 0
        override fun execute(action: () -> Unit) = action()
        override fun schedule(delayMs: Long, action: () -> Unit) = StandardSourceRecoveryTask {}
        override fun drainAndClose(timeoutMs: Long): Boolean = ++attempts >= 3
        override fun close() = Unit
    }
    val executor = RetryingExecutor()
    val platform = RecoveryTestPlatform()
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.2", 8888), platform,
        { RecoveryTestSession(999, "peer-a", true) }, executor = executor,
        firstRequestId = 501,
    )
    owner.start()
    check(!owner.stopAndDrain()) { "first executor drain failure was forgotten" }
    check(!owner.stopAndDrain()) { "second executor drain failure was forgotten" }
    check(owner.stopAndDrain() && executor.attempts == 3)
}

private fun staleEncoderTransactionsAreCancelled() {
    val h = harness()
    val pending = mutableMapOf<Long, (Boolean) -> Unit>()
    val cancelled = mutableListOf<Long>()
    val activated = mutableListOf<Long>()
    h.owner.attachMedia(StandardSourceMediaAttachment(
        config,
        { gate, complete -> pending[gate.token] = complete },
        { gate, complete -> activated += gate.token; complete(gate.activate {}) },
        { gate -> h.keyframes += gate.token },
        { gate -> cancelled += gate.token },
        { error(it) },
    ))
    val first = h.sessions[0]
    first.configured?.invoke()
    val oldToken = pending.keys.single()
    first.fail(StandardSourceSessionFailure.Network)
    val second = h.sessions[1]
    second.configured?.invoke()
    val newToken = pending.keys.single { it != oldToken }
    pending.getValue(oldToken)(true)
    check(oldToken in cancelled && oldToken !in activated) {
        "late prepared encoder generation was activated after its binding detached"
    }
    pending.getValue(newToken)(true)
    check(activated == listOf(newToken) && h.keyframes == listOf(newToken)) {
        "stale prepared encoder blocked the replacement generation"
    }
    val queued = StandardSourceEncoderGenerationGate(9)
    queued.cancel()
    var swaps = 0
    check(!queued.activate { swaps += 1 } && swaps == 0) {
        "queued stale activation swapped the VirtualDisplay surface"
    }
    h.owner.close()
}

private fun platformDrainFailurePublishesTerminalExactlyOnce() {
    val h = harness(closeThrows = { true })
    val terminal = mutableListOf<StandardSourceRecoverySnapshot>()
    h.owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminal += it }
    h.sessions.single().fail(StandardSourceSessionFailure.Network)
    check(h.owner.snapshot().phase == StandardSourceRecoveryPhase.Terminal && terminal.size == 1) {
        "session drain failure remained falsely Recovering or duplicated Terminal"
    }
    check(h.owner.evidenceSnapshot() == null)
    check(!h.owner.stopAndDrain())

    val executor = RecoveryTestExecutor()
    val unusable = object : StandardSourceDialTransport {
        override var onConnected: (() -> Unit)? = null
        override var onBytes: ((ByteArray) -> Unit)? = null
        override var onClosed: (() -> Unit)? = null
        override var onFailure: ((String) -> Unit)? = null
        override fun connect(endpoint: StandardSourceEndpoint) = Unit
        override fun trySend(bytes: ByteArray) = false
        override fun close() = Unit
        override fun closeAndDrain(timeoutMs: Long) = false
    }
    val path = StandardSourcePathObservation(77, "wifi", null, null)
    val platform = object : StandardSourceConnectionPlatform {
        override fun start(observer: (StandardSourcePathObservation) -> Unit) = observer(path)
        override fun observation() = path
        override fun discoveryFingerprint() = "unused-transport"
        override fun makeTransport(defaultRoute: Boolean) = StandardSourceRouteTransport(
            StandardSourceDialRouteKind.Preferred, 77, "wifi", unusable,
        )
        override fun close() = Unit
    }
    val creation = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.3", 8888), platform, { error("create failed") },
        executor = executor, firstRequestId = 701,
    )
    val creationTerminal = mutableListOf<StandardSourceRecoverySnapshot>()
    creation.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) {
        creationTerminal += it
    } }
    creation.start()
    check(creation.snapshot().phase == StandardSourceRecoveryPhase.Terminal &&
        creationTerminal.size == 1) {
        "unused transport drain failure did not publish exactly one Terminal"
    }
    check(!creation.stopAndDrain())
}

private fun platformTerminalOwnsAndRetriesTheDetachedBinding() {
    val h = harness(closeFailures = { 2 })
    val terminal = mutableListOf<StandardSourceRecoverySnapshot>()
    h.owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminal += it }
    check(StandardSourceRecoveryDrain.claim(h.owner))
    h.platform.emit(StandardSourcePathObservation(null, null, null, null,
        StandardSourcePathTerminalReason.RouteDrainFailed))
    check(terminal.size == 1 && h.sessions.single().closed == 1) {
        "platform terminal did not detach and close its exact active binding once"
    }
    check(!h.owner.stopAndDrain() && StandardSourceRecoveryDrain.currentForTesting() === h.owner) {
        "failed detached binding cleanup reported drained or released the process lease"
    }
    check(h.owner.stopAndDrain() && h.sessions.single().closed == 3 && terminal.size == 1) {
        "detached platform-terminal binding was lost instead of retried exactly"
    }
    StandardSourceRecoveryDrain.releaseLease(h.owner)
}

private fun mediaRouteRetainsEveryLedgerUntilExactRetirementSucceeds() {
    var created = 0
    var oldCloseAttempts = 0
    val terminal = mutableListOf<String>()
    val route = StandardSourceRecoveryMediaRoute(terminal::add) {
        val epoch = StandardSourceStreamEpoch.take()
        val ledger = StandardSourceMediaLedger(epoch, 1)
        created += 1
        if (created == 1) StandardSourceDetachedMediaSink(epoch, ledger) {
            oldCloseAttempts += 1
            if (oldCloseAttempts <= 2) error("synthetic detached close failure")
            ledger.close()
        } else StandardSourceDetachedMediaSink(epoch, ledger)
    }
    check(!route.activate(7) { true } && terminal.size == 1) {
        "activation published success after old detached ledger retirement failed"
    }
    check(runCatching(route::close).isFailure && terminal.size == 1) {
        "route close forgot the retiring ledger or duplicated its terminal"
    }
    check(runCatching(route::close).isSuccess && oldCloseAttempts == 3) {
        "route close did not retain and retry the exact failed ledger"
    }
}

private fun ownerConstructionAndStartFailuresAreTransactional() {
    val acquisitionPlatform = RecoveryTestPlatform()
    lateinit var runtime: StandardSourceConnectionRecoveryRuntime
    check(runCatching { standardSourceAcquireRecoveryOwnerResources(acquisitionPlatform, {
        StandardSourceConnectionRecoveryRuntime(801).also { runtime = it }
    }, { error("synthetic media route construction") }) }.isFailure)
    check(acquisitionPlatform.closed == 1 && runCatching(runtime::snapshot).isFailure) {
        "owner construction failure leaked its platform or prior Rust runtime"
    }

    val invalidPlatform = RecoveryTestPlatform()
    check(runCatching { StandardSourceConnectionRecoveryOwner(StandardSourceEndpoint("10.0.0.8", 8),
        invalidPlatform, { RecoveryTestSession(1, "peer", true) }, heartbeatIntervalMs = 0)
    }.isFailure && invalidPlatform.closed == 1) {
        "invalid owner construction leaked its transferred platform"
    }

    val startPlatform = RecoveryTestPlatform(throwOnStart = true)
    val startOwner = StandardSourceConnectionRecoveryOwner(StandardSourceEndpoint("10.0.0.9", 9),
        startPlatform, { RecoveryTestSession(2, "peer", true) },
        executor = RecoveryTestExecutor(), firstRequestId = 901)
    val terminals = mutableListOf<StandardSourceRecoverySnapshot>()
    startOwner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminals += it }
    startOwner.start()
    check(terminals.size == 1 && startOwner.snapshot().phase == StandardSourceRecoveryPhase.Terminal) {
        "platform start exception escaped without one typed owner terminal"
    }
    check(startOwner.stopAndDrain() && startPlatform.closed == 1)
}

private fun constructionRollbackQuarantinesEveryExactRecoveryResource() {
    var allowRelease = false
    var platformCloses = 0
    val path = StandardSourcePathObservation(null, null, null, null)
    val platform = object : StandardSourceConnectionPlatform {
        override fun start(observer: (StandardSourcePathObservation) -> Unit) = Unit
        override fun observation() = path
        override fun discoveryFingerprint() = "construction-quarantine"
        override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport? = null
        override fun close() {
            platformCloses += 1
            if (!allowRelease) error("synthetic platform rollback failure")
        }
    }
    var runtimeFrees = 0
    lateinit var runtime: StandardSourceConnectionRecoveryRuntime
    var routeCloses = 0
    lateinit var route: StandardSourceRecoveryMediaRoute
    check(runCatching { standardSourceAcquireRecoveryOwnerResources(platform, {
        StandardSourceConnectionRecoveryRuntime(1801, freeHandle = { handle ->
            runtimeFrees += 1
            if (!allowRelease) error("synthetic runtime rollback failure")
            StandardSourceConnectionRecoveryNative.nativeFree(handle)
        }).also { runtime = it }
    }, {
        StandardSourceRecoveryMediaRoute(detachedFactory = {
            val epoch = StandardSourceStreamEpoch.take()
            val ledger = StandardSourceMediaLedger(epoch, 1)
            StandardSourceDetachedMediaSink(epoch, ledger) {
                routeCloses += 1
                if (!allowRelease) error("synthetic media-route rollback failure")
                ledger.close()
            }
        }).also { route = it }
    }, { _, _ -> error("synthetic owner publication failure") }) }.isFailure)
    check(StandardSourceRecoveryDrain.retainedConstructionForTesting(platform) &&
        StandardSourceRecoveryDrain.retainedConstructionForTesting(runtime) &&
        StandardSourceRecoveryDrain.retainedConstructionForTesting(route)) {
        "recovery constructor rollback lost an exact platform/runtime/media owner"
    }

    val contender = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.81", 8888), RecoveryTestPlatform(),
        { RecoveryTestSession(1810, "peer", true) },
        executor = RecoveryTestExecutor(), firstRequestId = 1810,
    )
    check(!StandardSourceRecoveryDrain.claim(contender)) {
        "construction quarantine admitted a new process recovery owner"
    }
    allowRelease = true
    val deadline = System.nanoTime() + java.util.concurrent.TimeUnit.SECONDS.toNanos(2)
    while (StandardSourceRecoveryDrain.hasOwner() && System.nanoTime() < deadline) Thread.sleep(5)
    check(!StandardSourceRecoveryDrain.hasOwner() && runtimeFrees >= 2 && routeCloses >= 2 &&
        platformCloses >= 2 && runCatching(runtime::snapshot).isFailure) {
        "construction quarantine did not retry and release every exact owner"
    }
    check(StandardSourceRecoveryDrain.claim(contender))
    check(contender.stopAndDrain())
    StandardSourceRecoveryDrain.releaseLease(contender)
}

private fun everyRejectedUnpublishedRouteIsDrainedOrQuarantined() {
    class RejectedTransport(var failures: Int = 0) : StandardSourceDialTransport {
        override var onConnected: (() -> Unit)? = null
        override var onBytes: ((ByteArray) -> Unit)? = null
        override var onClosed: (() -> Unit)? = null
        override var onFailure: ((String) -> Unit)? = null
        var closes = 0
        override fun connect(endpoint: StandardSourceEndpoint) = Unit
        override fun trySend(bytes: ByteArray) = false
        override fun close() = Unit
        override fun closeAndDrain(timeoutMs: Long): Boolean {
            closes += 1
            return failures-- <= 0
        }
    }
    fun owner(
        transport: RejectedTransport,
        remainsCurrent: () -> Boolean,
    ): StandardSourceConnectionRecoveryOwner {
        val path = StandardSourcePathObservation(61, "rejected", null, null)
        val platform = object : StandardSourceConnectionPlatform {
            var made = 0
            override fun start(observer: (StandardSourcePathObservation) -> Unit) = observer(path)
            override fun observation() = path
            override fun discoveryFingerprint() = "rejected"
            override fun makeTransport(defaultRoute: Boolean): StandardSourceRouteTransport {
                made += 1
                return if (made == 1) StandardSourceRouteTransport(
                    StandardSourceDialRouteKind.Preferred, 61, "rejected", transport, remainsCurrent,
                ) else StandardSourceRouteTransport(StandardSourceDialRouteKind.Preferred, 61,
                    "rejected", RejectedTransport(), { true })
            }
            override fun close() = Unit
        }
        return StandardSourceConnectionRecoveryOwner(
            StandardSourceEndpoint("10.0.0.61", 8888), platform,
            { error("rejected route reached session publication") },
            executor = RecoveryTestExecutor(), firstRequestId = 1601,
        )
    }

    val throwing = RejectedTransport()
    owner(throwing) { error("synthetic route fence failure") }.run {
        check(runCatching(::start).isSuccess) { "throwing route fence escaped its owner" }
        check(snapshot().phase == StandardSourceRecoveryPhase.Terminal && throwing.closes == 1) {
            "throwing unpublished route fence did not drain and publish typed Terminal"
        }
        check(stopAndDrain())
    }

    val revoked = RejectedTransport()
    owner(revoked) { false }.run {
        start()
        check(revoked.closes == 1) { "revoked unpublished route was not drained" }
        check(stopAndDrain())
    }

    val quarantined = RejectedTransport(failures = 1)
    owner(quarantined) { false }.run {
        check(StandardSourceRecoveryDrain.claim(this))
        start()
        check(snapshot().phase == StandardSourceRecoveryPhase.Terminal && quarantined.closes == 1)
        check(!StandardSourceRecoveryDrain.claim(owner(RejectedTransport()) { false })) {
            "failed unpublished route drain admitted a new process owner"
        }
        check(stopAndDrain() && quarantined.closes == 2) {
            "quarantined unpublished route was not retried as the exact transport"
        }
        StandardSourceRecoveryDrain.releaseLease(this)
    }
}

private fun teardownCallbackFailuresRetainBindingAndAlwaysCompleteStopLatch() {
    val h = harness()
    var cancelAttempts = 0
    h.owner.attachMedia(StandardSourceMediaAttachment(
        config,
        { _, complete -> complete(true) },
        { gate, complete -> complete(gate.activate {}) },
        {},
        {
            cancelAttempts += 1
            if (cancelAttempts <= 2) error("synthetic encoder cancel failure")
        },
        { error(it) },
    ))
    h.sessions.single().configured?.invoke()
    val terminal = mutableListOf<StandardSourceRecoverySnapshot>()
    h.owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminal += it }
    check(runCatching { h.owner.stopAndDrain() }.getOrNull() == false) {
        "throwing encoder cancellation escaped or falsely completed stop"
    }
    check(terminal.size == 1 && h.owner.snapshot().session?.generation ==
        h.sessions.single().snapshot().generation) {
        "teardown failure did not publish one Terminal while retaining the binding"
    }
    check(h.owner.stopAndDrain() && cancelAttempts == 3 && h.sessions.single().closed == 1) {
        "stop retry did not detach and close the exact retained binding"
    }

    val callbackSession = RecoveryTestSession(
        1901, "peer", readyOnStart = true, callbackDetachFailures = 6,
    )
    val callbackOwner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.91", 8888), RecoveryTestPlatform(), { callbackSession },
        executor = RecoveryTestExecutor(), firstRequestId = 1901,
    )
    val callbackTerminal = mutableListOf<StandardSourceRecoverySnapshot>()
    callbackOwner.onSnapshot = {
        if (it.phase == StandardSourceRecoveryPhase.Terminal) callbackTerminal += it
    }
    callbackOwner.start()
    check(runCatching { callbackOwner.stopAndDrain() }.getOrNull() == false &&
        callbackTerminal.size == 1 && callbackOwner.snapshot().session != null) {
        "throwing callback detach escaped, lost its binding, or stranded the stop latch"
    }
    check(callbackOwner.stopAndDrain() && callbackSession.closed == 1 &&
        callbackTerminal.size == 1) {
        "callback detach retry did not close the retained session exactly once"
    }
}

private fun throwingCancellationRetainsEveryExactTaskAndProcessLease() {
    fun probe(
        label: String,
        ready: Boolean,
        failingDelay: Long?,
        configureMedia: Boolean = false,
    ) {
        val executor = ThrowingCancellationExecutor { delay ->
            if (failingDelay == null || delay == failingDelay) 2 else 0
        }
        val session = RecoveryTestSession(2001, "peer", ready)
        val owner = StandardSourceConnectionRecoveryOwner(
            StandardSourceEndpoint("10.0.0.101", 8888), RecoveryTestPlatform(), { session },
            executor = executor, firstRequestId = 2001, heartbeatIntervalMs = 51,
            heartbeatTimeoutMs = 31, firstFrameTimeoutMs = 21,
            mediaProgressTimeoutMs = 41, mediaProgressGraceMs = 16,
        )
        val terminals = mutableListOf<StandardSourceRecoverySnapshot>()
        owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminals += it }
        check(StandardSourceRecoveryDrain.claim(owner))
        owner.start()
        if (configureMedia) {
            owner.attachMedia(attachment(mutableListOf()))
            session.configured?.invoke()
        }
        check(!owner.stopAndDrain() && StandardSourceRecoveryDrain.isCurrent(owner) &&
            terminals.size == 1) {
            "$label cancellation failure escaped, lost its lease, or missed one Terminal"
        }
        check(owner.stopAndDrain() && terminals.size == 1) {
            "$label cancellation did not retry its exact task or duplicated Terminal"
        }
        if (failingDelay == null) check(executor.totalAttempts() >= 3)
        else check(executor.attempts(failingDelay) == 3) {
            "$label exact cancellation attempts=${executor.attempts(failingDelay)}"
        }
        StandardSourceRecoveryDrain.releaseLease(owner)
    }
    probe("recovery timer", ready = false, failingDelay = null)
    probe("heartbeat", ready = true, failingDelay = 51)
    probe("first-frame", ready = true, failingDelay = 21, configureMedia = true)
}

private fun simultaneousHeartbeatCancellationsRetainIndependentRetryAuthority() {
    val executor = ThrowingCancellationExecutor { delay -> when (delay) {
        51L -> 2
        31L -> 1
        else -> 0
    } }
    val session = RecoveryTestSession(2201, "peer", readyOnStart = true)
    val owner = StandardSourceConnectionRecoveryOwner(
        StandardSourceEndpoint("10.0.0.103", 8888), RecoveryTestPlatform(), { session },
        executor = executor, firstRequestId = 2201, heartbeatIntervalMs = 51,
        heartbeatTimeoutMs = 31, firstFrameTimeoutMs = 21,
        mediaProgressTimeoutMs = 41, mediaProgressGraceMs = 16,
    )
    val terminals = mutableListOf<StandardSourceRecoverySnapshot>()
    owner.onSnapshot = { if (it.phase == StandardSourceRecoveryPhase.Terminal) terminals += it }
    check(StandardSourceRecoveryDrain.claim(owner))
    owner.start()
    executor.fire(51)
    check(session.heartbeat == listOf(1L)) { "heartbeat did not arm its deadline" }
    check(!owner.stopAndDrain(100) && executor.attempts(51) > 0 &&
        executor.attempts(31) > 0 && terminals.size == 1 &&
        StandardSourceRecoveryDrain.isCurrent(owner)) {
        "simultaneous heartbeat cancellation did not attempt both tasks and complete stop latch"
    }
    var drained = false
    repeat(8) {
        if (!drained) drained = owner.stopAndDrain(100)
        if (!drained) check(StandardSourceRecoveryDrain.isCurrent(owner))
    }
    check(drained && executor.attempts(51) == 3 && executor.attempts(31) == 2 &&
        terminals.size == 1) {
        "heartbeat/deadline exact retries did not eventually drain with one Terminal"
    }
    StandardSourceRecoveryDrain.releaseLease(owner)
}

fun main() {
    sameBindingGeometryReplacementReachesWriterTwice()
    resizeRetriesOnlyUnadmittedCurrentGeometry()
    recoveryPreservesMediaOwnerAndFencesOldCallbacks()
    repeatedRediscoveryConsumesOneRetryAtATime()
    sameEndpointBackoffAndHeartbeatAreFenced()
    canonicalByeIsTerminalButEofRecovers()
    identityEvidenceAndTerminalDrainFailClosed()
    teardownAdmissionRevokesEvidenceBeforeFirstExternalMutation()
    stopAdmissionRevokesEvidenceBeforeBlockedSerialExecutorRuns()
    routeRevokeInvalidatesTheFinalEvidenceVersionCommit()
    recoveryAdmissionRevokesEvidenceBeforeBlockedExecutorRuns()
    terminalAdmissionRevokesEvidenceBeforeBlockedExecutorRuns()
    pausedOldEvidencePublicationCannotUndoRevocation()
    callbackRegistrationFailureIsTypedTransactionalAndRetryable()
    routeSwapAndRollingMediaLivenessAreFenced()
    aQuietSurfaceSurvivesWithoutInventingProgress()
    quietSurfaceStillFailsOnMissingProgressEvidence()
    println("ok: quiet Surface, worker stall, first IDR, pending writes and stale timers remain distinct")
    executorDrainFailureIsNeverForgotten()
    staleEncoderTransactionsAreCancelled()
    platformDrainFailurePublishesTerminalExactlyOnce()
    platformTerminalOwnsAndRetriesTheDetachedBinding()
    mediaRouteRetainsEveryLedgerUntilExactRetirementSucceeds()
    ownerConstructionAndStartFailuresAreTransactional()
    constructionRollbackQuarantinesEveryExactRecoveryResource()
    everyRejectedUnpublishedRouteIsDrainedOrQuarantined()
    teardownCallbackFailuresRetainBindingAndAlwaysCompleteStopLatch()
    throwingCancellationRetainsEveryExactTaskAndProcessLease()
    simultaneousHeartbeatCancellationsRetainIndependentRetryAuthority()
    println("ok: recoverable CloseSession preserves outer media and fences old callbacks")
    println("ok: fresh session uses new epoch, config barrier, IDR, heartbeat and Rust backoff")
    println("ok: identity pin, atomic evidence and teardown failures fail closed")
    println("ok: route swap and rolling media liveness are binding/epoch fenced")
    println("ok: stale encoder prepare/activate transactions cannot swap or block recovery")
    println("ok: platform drain failure publishes one fail-closed Terminal snapshot")
    println("ok: simultaneous heartbeat/deadline cancellation retains both exact retries and one Terminal")
    println("ok: same-binding geometry keeps route admission and stream epoch across two resizes")
}
