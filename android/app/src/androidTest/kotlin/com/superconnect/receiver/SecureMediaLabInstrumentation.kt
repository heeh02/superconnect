package com.superconnect.receiver

import android.app.Activity
import android.app.Instrumentation
import android.os.Bundle
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong

/**
 * Device-only secure-media lab runner. It exercises the production receiver/session/decoder
 * objects without changing the production Activity, commercial gate, or exported component graph.
 * The runner reports only observed callbacks; its test-owned Surface is not physical scanout evidence,
 * and it never publishes a device or license receipt.
 */
class SecureMediaLabInstrumentation : Instrumentation() {
    override fun onCreate(arguments: Bundle?) {
        super.onCreate(arguments)
        start()
    }

    override fun onStart() {
        super.onStart()
        runLab()
    }

    private fun runLab() {
        val facts = MediaFacts()
        val sessionReady = CountDownLatch(1)
        val listening = CountDownLatch(1)
        val presented = CountDownLatch(1)
        val peerClosed = CountDownLatch(1)
        val failed = AtomicBoolean(false)
        val sessionGeneration = AtomicLong(0)
        val receiverProgress = ReceiverProgressRuntime()
        val videoSync = VideoSyncGate()
        var recoveryOwner: ReceiverMediaRecoveryOwner? = null
        var decoderRecoveryCallbacks: ReceiverDecoderRecoveryCallbacks? = null
        val receiverPeerId = "android-lab-receiver"
        val sourcePeerId = "mac-source"
        val secret = ByteArray(SECRET_BYTES) { SECRET_BYTE }
        var labSurface: LabDecoderSurface? = null
        var decoder: VideoDecoder? = null
        var listener: TcpServerTransport? = null
        var host: ReceiverSessionHost? = null
        var receiverProgressFeedback: ReceiverProgressFeedbackController? = null
        var resultCode = Activity.RESULT_CANCELED
        var result: Bundle? = null

        fun report(state: String, extra: Bundle.() -> Unit = {}) {
            val value = Bundle().apply {
                putString("state", state)
                putString("receiverPeerId", receiverPeerId)
                putString("sourcePeerId", sourcePeerId)
                putBoolean("physicalScanout", false)
                synchronized(facts) {
                    putInt("received", facts.received.size)
                    putInt("submitted", facts.submitted.size)
                    putInt("decoderOutput", facts.decoderOutput.size)
                    putInt("renderCalled", facts.renderCalled.size)
                    putInt("presented", facts.presented.size)
                    putString("receivedIds", facts.received.joinToString(","))
                    putString("presentedIds", facts.presented.joinToString(","))
                    putInt("submitAccepted", facts.submitAccepted)
                    putInt("submitRejected", facts.submitRejected)
                    putLong("lastSubmitRejectedId", facts.lastSubmitRejectedId)
                    putInt("syncGateDropped", facts.syncGateDropped)
                    putLong("lastSyncGateDropId", facts.lastSyncGateDropId)
                    putInt("keyframeRequestCalls", facts.keyframeRequestCalls)
                }
                receiverProgress.snapshot()?.let { snapshot ->
                    putLong("receiverComplete", snapshot.receiverCompleteCount)
                    putLong("decoderSubmitted", snapshot.decoderSubmitCount)
                    putLong("decoderOutput", snapshot.decoderOutputCount)
                    putLong("renderCalledRust", snapshot.renderCalledCount)
                    putLong("presentedRust", snapshot.presentedCount)
                }
                extra()
            }
            sendStatus(2, value)
        }

        try {
            nativeSessionSmoke(receiverPeerId)
            report("JNI_SESSION_READY")
            labSurface = LabDecoderSurface.create(VIDEO_WIDTH, VIDEO_HEIGHT)

            val receiver = ReceiverSessionHost(
                caps = ReceiverCaps(
                    codecs = listOf("h264"), pen = true,
                    screenWidth = VIDEO_WIDTH, screenHeight = VIDEO_HEIGHT,
                    scale = 1f, refreshRate = 60f,
                ),
                deviceName = "Android secure-media lab",
                peerId = receiverPeerId,
                authorizedCapabilities = ProductPolicy.authorizedCapabilityBits,
                intentProductProfileV2 = ProductPolicy.intentProductProfileV2,
                trustGate = { peerId, _, _, _, _, _, settle ->
                    if (peerId == sourcePeerId) {
                        settle(Session.TrustDecision.Steady(secret.copyOf()))
                    } else {
                        settle(Session.TrustDecision.Reject)
                    }
                },
                log = { message ->
                    if (message.contains("fatal", ignoreCase = true)) report("SESSION_LOG_FATAL")
                },
            )
            host = receiver
            receiverProgressFeedback = ReceiverProgressFeedbackController(
                progress = receiverProgress,
                sendReliableReplaceableControl = { generation, json ->
                    receiver.trySendReceiverProgress(generation, json)
                },
                awaitingKeyframe = { videoSync.isAwaitingKeyframe || decoder?.isStalled == true },
            )
            receiver.onRecoveryAnchor = { identity ->
                decoderRecoveryCallbacks?.onRecoveryAnchor(identity)
            }
            receiver.onAuthorized = { authorized, generation ->
                if (authorized) {
                    sessionGeneration.set(generation)
                    check(receiverProgressFeedback?.beginSession(generation) == true) {
                        "receiver progress runtime did not begin"
                    }
                    val owner = ReceiverMediaRecoveryOwner(receiverProgress.currentGeneration())
                    recoveryOwner?.close()
                    recoveryOwner = owner
                    decoderRecoveryCallbacks = ReceiverDecoderRecoveryCallbacks(
                        progress = receiverProgress,
                        recoveryOwner = owner,
                        decoderGeneration = receiverProgress::currentGeneration,
                        sendRecoveryControl = { type, identity ->
                            receiver.sendRecoveryControl(type, identity)
                            Unit
                        },
                    )
                    report("SESSION_AUTHORIZED") { putLong("generation", generation) }
                } else {
                    receiverProgressFeedback?.endSession(generation)
                    decoderRecoveryCallbacks = null
                    recoveryOwner?.close()
                    recoveryOwner = null
                    peerClosed.countDown()
                }
            }
            receiver.onPresentationFact = { fact ->
                when (fact.type) {
                    11 -> {
                        sessionReady.countDown()
                        report("SESSION_READY") { putLong("generation", fact.generation) }
                    }
                    13, 21 -> {
                        failed.set(true)
                        sessionReady.countDown()
                        presented.countDown()
                        peerClosed.countDown()
                        report("SESSION_FATAL") { putLong("generation", fact.generation) }
                    }
                    12 -> peerClosed.countDown()
                }
            }
            receiver.onVideoConfig = { width, height, codec, _, lowLatency ->
                report("VIDEO_CONFIG") {
                    putInt("width", width)
                    putInt("height", height)
                    putString("codec", codec)
                    putBoolean("lowLatency", lowLatency)
                }
                synchronized(facts) {
                    if (decoder == null) {
                        val created = VideoDecoder(
                            mime = VideoDecoder.mimeFor(codec),
                            width = width,
                            height = height,
                            surface = checkNotNull(labSurface).surface,
                            progressGeneration = receiverProgress.currentGeneration(),
                            policy = StandardLowLatencyDecoderPolicy(lowLatency),
                            log = { message -> if (message.contains("fatal", ignoreCase = true)) report("DECODER_LOG_FATAL") },
                        )
                        checkNotNull(decoderRecoveryCallbacks).attach(
                            decoder = created,
                            publishRecovery = {
                                receiverProgressFeedback?.publishNow()
                            },
                            requestKeyframe = {
                                receiver.requestKeyframeFromActive()
                                synchronized(facts) { facts.keyframeRequestCalls++ }
                            },
                            publishPresented = {},
                            fatal = { _, reason ->
                                receiverProgressFeedback?.publishNow()
                                failed.set(true)
                                presented.countDown()
                                peerClosed.countDown()
                                report("DECODER_FATAL") { putString("reason", reason) }
                            },
                        )

                        // The test wrappers observe only after the production progress/recovery
                        // callbacks have run; no stage is advanced twice here.
                        val originalDecoderSubmit = created.onDecoderSubmit
                        created.onDecoderSubmit = { fact ->
                            originalDecoderSubmit?.invoke(fact)
                            synchronized(facts) { facts.submitted += fact.sourceFrameId }
                        }
                        val originalDecoderOutput = created.onDecoderOutput
                        created.onDecoderOutput = { fact ->
                            originalDecoderOutput?.invoke(fact)
                            synchronized(facts) { facts.decoderOutput += fact.sourceFrameId }
                        }
                        val originalRenderCalled = created.onRenderCalled
                        created.onRenderCalled = { fact ->
                            originalRenderCalled?.invoke(fact)
                            synchronized(facts) { facts.renderCalled += fact.sourceFrameId }
                        }
                        val originalPresented = created.onPresented
                        created.onPresented = { fact ->
                            originalPresented?.invoke(fact)
                            val counted = synchronized(facts) {
                                facts.presented += fact.sourceFrameId
                                facts.received.contains(fact.sourceFrameId)
                            }
                            if (!counted) {
                                failed.set(true)
                                report("PRESENTED_ID_MISMATCH") {
                                    putLong("sourceFrameId", fact.sourceFrameId)
                                }
                            } else {
                                val localPresentedCount = synchronized(facts) { facts.presented.size }
                                val rustPresentedCount = receiverProgress.snapshot()?.presentedCount ?: 0L
                                if (localPresentedCount >= REQUIRED_PRESENTED_FRAMES &&
                                    rustPresentedCount >= REQUIRED_PRESENTED_FRAMES
                                ) {
                                    presented.countDown()
                                }
                            }
                            report("FRAME_PRESENTED") { putLong("sourceFrameId", fact.sourceFrameId) }
                        }
                        created.start()
                        decoder = created
                        videoSync.onDecoderStarted()
                    }
                }
            }
            receiver.onVideo = { frame ->
                val generation = receiverProgress.currentGeneration()
                val recoveryResult = recoveryOwner?.onFrame(frame, generation)
                val recoveryBinding = recoveryResult?.binding?.takeIf { recoveryResult.kind == 5 }
                // Match the production receiver: every received keyframe is an anchor fact; Rust
                // decides whether it activates the stream after recovery.
                receiverProgress.receiverComplete(
                    generation, frame.sourceFrameId, frame.isKeyframe,
                )
                if (videoSync.onFrame(frame.isKeyframe) == VideoFrameAction.Drop) {
                    synchronized(facts) {
                        facts.syncGateDropped++
                        facts.lastSyncGateDropId = frame.sourceFrameId
                    }
                    false
                } else {
                    val current = synchronized(facts) {
                        facts.received += frame.sourceFrameId
                        decoder
                    }
                    val submitted = current?.submit(
                        frame.payload, frame.isKeyframe, frame.sourceFrameId, recoveryBinding,
                    ) == true
                    synchronized(facts) {
                        if (submitted) {
                            facts.submitAccepted++
                        } else {
                            facts.submitRejected++
                            facts.lastSubmitRejectedId = frame.sourceFrameId
                        }
                    }
                    submitted
                }
            }

            val tcp = TcpServerTransport()
            listener = tcp
            tcp.onPeer = receiver::accept
            tcp.onListening = { address, port ->
                listening.countDown()
                report("READY") {
                    putString("address", address)
                    putInt("port", port)
                    putInt("timeoutSeconds", RECEIVE_TIMEOUT_SECONDS)
                }
            }
            tcp.onListenFailed = { address, firstPort ->
                failed.set(true)
                listening.countDown()
                report("LISTEN_FAILED") {
                    putString("address", address)
                    putInt("firstPort", firstPort)
                }
            }
            // Keep this listener explicitly Wireless so localhost is not treated as an auth bypass.
            tcp.start("127.0.0.1", 0, ListenerOrigin.Wireless)
            val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(RECEIVE_TIMEOUT_SECONDS.toLong())
            check(awaitBefore(deadline, listening)) {
                "listener did not become ready"
            }
            check(!failed.get()) { "listener/session failed before peer setup" }
            check(awaitBefore(deadline, sessionReady)) {
                "authenticated session did not become ready"
            }
            check(awaitBefore(deadline, presented)) {
                "ten decoder presentations with ten Rust progress facts were not observed"
            }
            synchronized(facts) {
                check(facts.presented.size >= REQUIRED_PRESENTED_FRAMES) {
                    "presented frame count below required threshold"
                }
                check(facts.submitted.containsAll(facts.presented)) {
                    "a presented source frame was not submitted by the decoder"
                }
                check(facts.decoderOutput.containsAll(facts.presented)) {
                    "a presented source frame had no decoder output"
                }
                check(facts.renderCalled.containsAll(facts.presented)) {
                    "a presented source frame had no render callback"
                }
            }
            val progressSnapshot = receiverProgress.snapshot()
                ?: error("receiver progress snapshot unavailable after presentation")
            check(progressSnapshot.receiverCompleteCount >= REQUIRED_PRESENTED_FRAMES) {
                "Rust receiverComplete count below required threshold"
            }
            check(progressSnapshot.decoderSubmitCount >= REQUIRED_PRESENTED_FRAMES) {
                "Rust decoderSubmit count below required threshold"
            }
            check(progressSnapshot.decoderOutputCount >= REQUIRED_PRESENTED_FRAMES) {
                "Rust decoderOutput count below required threshold"
            }
            check(progressSnapshot.renderCalledCount >= REQUIRED_PRESENTED_FRAMES) {
                "Rust renderCalled count below required threshold"
            }
            check(progressSnapshot.presentedCount >= REQUIRED_PRESENTED_FRAMES) {
                "Rust presented count below required threshold"
            }
            check(!failed.get()) { "secure-media lab observed a fatal callback" }
            report("MEDIA_READY")
            check(awaitBefore(deadline, peerClosed)) {
                "source peer did not close after receiving receiver_progress"
            }
            report("PASS")
            resultCode = Activity.RESULT_OK
            result = Bundle().apply { putString("status", "PASS") }
        } catch (error: Throwable) {
            failed.set(true)
            report("FAILURE") { putString("error", error.message ?: error.javaClass.simpleName) }
            result = Bundle().apply {
                putString("status", "FAILURE")
                putString("error", error.message ?: error.javaClass.simpleName)
            }
        } finally {
            val decoderToStop = synchronized(facts) { decoder.also { decoder = null } }
            decoderToStop?.stop()
            listener?.stop()
            host?.dispose()
            decoderRecoveryCallbacks = null
            recoveryOwner?.close()
            recoveryOwner = null
            receiverProgressFeedback?.close()
            videoSync.onDecoderStopped()
            labSurface?.close()
            secret.fill(0)
        }
        finish(resultCode, result ?: Bundle().apply { putString("status", "FAILURE") })
    }

    private fun nativeSessionSmoke(receiverPeerId: String) {
        val smoke = Session(
            frameWriter = NoopFrameWriter(),
            listenerOrigin = ListenerOrigin.Wireless,
            ownerId = 1,
            caps = ReceiverCaps(listOf("h264"), true, VIDEO_WIDTH, VIDEO_HEIGHT, 1f, 60f),
            deviceName = "Android secure-media lab",
            peerId = receiverPeerId,
        )
        smoke.dispose()
    }

    private class NoopFrameWriter : OrderedFrameWriter {
        private var nextOperation = 1L

        override fun send(
            bytes: ByteArray,
            binding: WriteCompletionBinding?,
            completion: ((WriteCompletion) -> Unit)?,
        ): WriteOperationId {
            val operation = WriteOperationId(nextOperation++)
            if (binding != null && completion != null) {
                completion(WriteCompletion(operation, binding, WriteCompletionResult.Written))
            }
            return operation
        }
    }

    private class MediaFacts {
        val received = linkedSetOf<Long>()
        val submitted = linkedSetOf<Long>()
        val decoderOutput = linkedSetOf<Long>()
        val renderCalled = linkedSetOf<Long>()
        val presented = linkedSetOf<Long>()
        var submitAccepted = 0
        var submitRejected = 0
        var lastSubmitRejectedId = 0L
        var syncGateDropped = 0
        var lastSyncGateDropId = 0L
        var keyframeRequestCalls = 0
    }

    private fun awaitBefore(deadlineNs: Long, latch: CountDownLatch): Boolean {
        val remainingNs = deadlineNs - System.nanoTime()
        return remainingNs > 0 && latch.await(remainingNs, TimeUnit.NANOSECONDS)
    }

    private companion object {
        const val SECRET_BYTES = 32
        const val SECRET_BYTE: Byte = 0x5a
        const val VIDEO_WIDTH = 640
        const val VIDEO_HEIGHT = 480
        const val REQUIRED_PRESENTED_FRAMES = 10
        const val RECEIVE_TIMEOUT_SECONDS = 120
    }
}
