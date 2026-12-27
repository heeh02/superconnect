package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.AuthCrypto
import com.superconnect.protocol.Frame
import com.superconnect.protocol.FrameCodec
import com.superconnect.protocol.FrameDecoder
import com.superconnect.protocol.InputCodec
import com.superconnect.protocol.InputEvent
import com.superconnect.protocol.InputType
import com.superconnect.protocol.VideoFrameMeta
import com.superconnect.protocol.VideoMetaFields
import java.net.Socket
import java.net.InetAddress
import java.net.ServerSocket
import java.util.concurrent.CopyOnWriteArrayList
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicLong
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import org.json.JSONObject

private val testCaps = ReceiverCaps(
    codecs = listOf("h264"),
    pen = true,
    screenWidth = 1920,
    screenHeight = 1200,
    scale = 2f,
    refreshRate = 60f,
)

fun main() {
    runVideoSyncGateChecks()
    checkDecodedFramePayloadOwnership()
    checkTrustDecisionDeliveryZeroizesUntransferredBuffers()
    checkEnrollmentMintFailureZeroizesPartialMaterial()
    checkEnrollmentMintTransfersExactMaterialAndDefersPersistence()
    checkAuthAckWaitsForMatchingWriterCompletion()
    checkTcpPeerCompletionGatesSubsequentIngress()
    checkAuthAckWriteFailureIsTerminalAndDuplicateSafe()
    checkDuplicateEarlyAuthAckCompletionFailsClosed()
    checkLateTrustDecisionIsOverwritten()
    checkPeerCompletionFollowsFullWriteAndFlush()
    checkPeerPartialWriteCrashFailsAndCancelsExactlyOnce()
    checkPeerCloseCancelsInFlightAndQueuedWritesExactlyOnce()
    checkCloseAfterWritesIdentifierExhaustionFailsClosed()
    checkPeerIncomingCallbackCopyIsOverwritten()
    checkReceiverProgressIsReplaceableAndLowPriority()
    checkProgressSubmissionOutsideQueueLock()
    checkSilentPeerDoesNotBlockAccept()
    checkSilentPeerDoesNotBlockAuthenticatedPeer()
    checkAuthenticationRaceAcknowledgesOneWinner()
    checkWiredRejectsLegacyAndUnnegotiatedInput()
    checkWiredReceiverSealsApplicationInputAfterReady()
    checkWiredSurvivesLanRestarts()
    checkWiredRecoversAfterInitialBindFailure()
    println("Android receiver lifecycle: all transport/session checks passed")
}

private fun checkDecodedFramePayloadOwnership() {
    val control = ByteArray(32) { 1 }
    consumeSessionFrame(Frame(Channel.CONTROL.value, 0, control)) { _, _, _ -> false }
    check(control.all { it == 0.toByte() })

    val unknown = ByteArray(32) { 2 }
    consumeSessionFrame(Frame(Channel.INPUT.value, 0, unknown)) { _, _, _ -> false }
    check(unknown.all { it == 0.toByte() }) { "unhandled decoded payload was retained" }

    val droppedVideo = ByteArray(32) { 3 }
    consumeSessionFrame(Frame(Channel.VIDEO.value, 0, droppedVideo)) { _, _, _ -> false }
    check(droppedVideo.all { it == 0.toByte() }) { "dropped VIDEO payload was retained" }

    val transferredVideo = ByteArray(32) { 4 }
    consumeSessionFrame(Frame(Channel.VIDEO.value, 0, transferredVideo)) { _, _, _ -> true }
    check(transferredVideo.all { it == 4.toByte() }) { "transferred VIDEO payload was overwritten" }
    transferredVideo.fill(0)

    val exceptional = ByteArray(32) { 5 }
    try {
        consumeSessionFrame(Frame(Channel.STATS.value, 0, exceptional)) { _, _, _ ->
            throw AssertionError("synthetic route failure")
        }
    } catch (_: AssertionError) {}
    check(exceptional.all { it == 0.toByte() }) { "exceptional route retained decoded bytes" }

    val valid = ByteArray(32) { 6 }
    val throwing = ByteArray(32) { 7 }
    val unvisited = ByteArray(32) { 8 }
    var routes = 0
    check(runCatching {
        consumeSessionFrames(listOf(
            Frame(Channel.CONTROL.value, 0, valid),
            Frame(Channel.CONTROL.value, 0, throwing),
            Frame(Channel.CONTROL.value, 0, unvisited),
        )) { _, _, _ ->
            routes += 1
            if (routes == 2) throw AssertionError("synthetic coalesced route failure")
            false
        }
    }.isFailure)
    check(routes == 2 && listOf(valid, throwing, unvisited).all { payload ->
        payload.all { it == 0.toByte() }
    }) { "coalesced route failure retained current or unvisited decoded payloads" }

    val transferredBeforeFailure = ByteArray(32) { 9 }
    val laterFailure = ByteArray(32) { 10 }
    check(runCatching {
        consumeSessionFrames(listOf(
            Frame(Channel.VIDEO.value, 0, transferredBeforeFailure),
            Frame(Channel.CONTROL.value, 0, laterFailure),
        )) { channel, _, _ ->
            if (channel == Channel.VIDEO.value) true
            else throw AssertionError("synthetic failure after ownership transfer")
        }
    }.isFailure)
    check(transferredBeforeFailure.any { it != 0.toByte() } &&
        laterFailure.all { it == 0.toByte() }) {
        "batch cleanup corrupted an earlier transfer or retained the failing payload"
    }
    transferredBeforeFailure.fill(0)
}

private fun checkTrustDecisionDeliveryZeroizesUntransferredBuffers() {
    val dismissedThenTransferred = ByteArray(32) { 6 }
    var delivered = false
    deliverTrustDecision(
        Session.TrustDecision.Steady(dismissedThenTransferred),
        dismiss = { error("synthetic UI failure") },
        resolve = { delivered = true },
    )
    check(delivered && dismissedThenTransferred.any { it != 0.toByte() }) {
        "UI dismissal failure blocked a valid ownership transfer"
    }
    dismissedThenTransferred.fill(0)

    val secret = ByteArray(32) { 7 }
    val privateKey = ByteArray(32) { 8 }
    val publicKey = ByteArray(65) { 9 }
    deliverTrustDecision(
        Session.TrustDecision.Enroll(secret, privateKey, publicKey),
        dismiss = null,
        resolve = { error("synthetic resolver failure") },
    )
    check(secret.all { it == 0.toByte() } && privateKey.all { it == 0.toByte() } &&
        publicKey.all { it == 0.toByte() }) {
        "failed trust-decision transfer retained enrollment buffers"
    }
}

private fun checkEnrollmentMintFailureZeroizesPartialMaterial() {
    var minted: ByteArray? = null
    val failure = runCatching {
        mintEnrollmentDecision(
            peerId = "mint-failure-peer",
            newSecret = { ByteArray(32) { 0x4a }.also { minted = it } },
            newKeyPair = { error("synthetic keypair failure") },
            persist = { _, _ -> error("persistence must not run") },
        )
    }
    check(failure.isFailure && checkNotNull(minted).all { it == 0.toByte() }) {
        "keypair failure retained a newly minted pairing secret"
    }
}

private fun checkEnrollmentMintTransfersExactMaterialAndDefersPersistence() {
    val mintedSecret = ByteArray(32) { 0x51 }
    val mintedPrivate = ByteArray(32) { 0x52 }
    val mintedPublic = ByteArray(65) { 0x53 }
    var persisted = 0
    val decision = mintEnrollmentDecision(
        peerId = "mint-success-peer",
        newSecret = { mintedSecret },
        newKeyPair = { mintedPrivate to mintedPublic },
        persist = { secret, peerId ->
            check(secret === mintedSecret && peerId == "mint-success-peer")
            persisted += 1
            true
        },
    )
    check(decision.secret === mintedSecret && decision.tabletEphPriv === mintedPrivate &&
        decision.tabletEphPub === mintedPublic && persisted == 0) {
        "successful enrollment mint copied material or persisted before the reducer effect"
    }
    check(decision.persist() && persisted == 1)
    decision.zeroizeSensitive()
    check(mintedSecret.all { it == 0.toByte() } && mintedPrivate.all { it == 0.toByte() } &&
        mintedPublic.all { it == 0.toByte() }) {
        "completed enrollment decision did not release its exact minted material"
    }
}

private data class ControlledWrite(
    val frame: ByteArray,
    val operation: WriteOperationId,
    val binding: WriteCompletionBinding,
    val completion: (WriteCompletion) -> Unit,
)

private class ControlledFrameWriter(
    private val duplicateFinalBeforeReturn: Boolean = false,
) : OrderedFrameWriter {
    private val nextOperation = AtomicLong(1)
    val ordinaryFrames = CopyOnWriteArrayList<ByteArray>()
    val borrowedInputs = CopyOnWriteArrayList<ByteArray>()
    var completedWrite: ControlledWrite? = null
        private set

    override fun send(
        bytes: ByteArray,
        binding: WriteCompletionBinding?,
        completion: ((WriteCompletion) -> Unit)?,
    ): WriteOperationId {
        check((binding == null) == (completion == null))
        val operation = WriteOperationId(nextOperation.getAndIncrement())
        borrowedInputs += bytes
        if (binding == null) {
            ordinaryFrames += bytes.copyOf()
        } else {
            check(completion != null && completedWrite == null) { "unexpected second completed write" }
            completedWrite = ControlledWrite(bytes.copyOf(), operation, binding, completion)
            if (duplicateFinalBeforeReturn) {
                val value = WriteCompletion(operation, binding, WriteCompletionResult.Written)
                completion(value)
                completion(value)
            }
        }
        return operation
    }
}

private data class PendingAuthAck(
    val session: Session,
    val writer: ControlledFrameWriter,
    val secret: ByteArray,
    val decisionSecret: ByteArray,
    val readyCount: AtomicInteger,
    val committedCount: AtomicInteger,
)

private fun pendingAuthAck(
    onFatal: () -> Unit = {},
    onAdmissionRejected: () -> Unit = {},
    duplicateFinalBeforeReturn: Boolean = false,
): PendingAuthAck {
    val writer = ControlledFrameWriter(duplicateFinalBeforeReturn)
    val secret = ByteArray(32) { (it + 1).toByte() }
    val decisionSecret = secret.copyOf()
    val sourcePeerId = "android-auth-source"
    val receiverPeerId = "android-auth-receiver"
    val readyCount = AtomicInteger(0)
    val committedCount = AtomicInteger(0)
    val session = Session(
        frameWriter = writer,
        listenerOrigin = ListenerOrigin.Wireless,
        ownerId = 991,
        caps = testCaps,
        deviceName = "Auth Completion Receiver",
        peerId = receiverPeerId,
    )
    session.trustGate = { _, _, _, _, hasMacEphPub, _, settle ->
        check(hasMacEphPub) { "trust gate did not receive enrollment-key presence" }
        settle(Session.TrustDecision.Steady(decisionSecret))
    }
    session.onAuthenticationReady = { true }
    session.onFatal = onFatal
    session.onAdmissionRejected = onAdmissionRejected
    session.onReady = { readyCount.incrementAndGet() }
    session.onCapabilityCommitted = { committedCount.incrementAndGet() }

    val (sourcePrivateKey, sourcePublicKey) = AuthCrypto.newEphemeralKeyPair()
    try {
        val hello = SessionHelloMessage(
            kind = SessionHelloWireNative.KIND_HELLO,
            legacyRole = "mac",
            authVersion = 1,
            recordVersion = 1,
            frameMetaVersion = 2,
            peerId = sourcePeerId,
            platform = "android",
            deviceName = "Auth Completion Source",
            supportedRoles = setOf("host"),
            desiredRole = "host",
            projectionMode = "extend",
            caps = SessionHelloCaps(maxWidth = 1920, maxHeight = 1080, hidpi = true),
            enrollmentKey = sourcePublicKey,
        )
        val helloPayload = checkNotNull(SessionHelloWireNative.encode(hello))
        session.onBytes(FrameCodec.encode(Channel.CONTROL, 0, helloPayload))
        check(writer.ordinaryFrames.size == 1) { "receiver did not emit the challenge hello_ack" }
        val helloAck = checkNotNull(SessionHelloWireNative.decode(
            controlPayload(writer.ordinaryFrames.single())))
        val receiverChallenge = checkNotNull(helloAck.challenge)
        val sourceChallenge = ByteArray(32) { 0x55.toByte() }
        val proof = AuthCrypto.createProof(secret, sourcePeerId, receiverPeerId, receiverChallenge)
        try {
            val auth = checkNotNull(AuthWireNative.encode(
                AuthWireMessage.Auth(proof, sourceChallenge)))
            val authFrame = FrameCodec.encode(Channel.CONTROL, 0, auth)
            try {
                session.onBytes(authFrame)
            } finally {
                auth.fill(0)
                authFrame.fill(0)
            }
        } finally {
            proof.fill(0)
            sourceChallenge.fill(0)
            receiverChallenge.fill(0)
        }
    } finally {
        sourcePrivateKey.fill(0)
        sourcePublicKey.fill(0)
    }

    val pending = checkNotNull(writer.completedWrite) { "receiver did not submit auth_ack" }
    val authAck = checkNotNull(AuthWireNative.decode(controlPayload(pending.frame)))
    check(authAck is AuthWireMessage.AuthAck) { "completed write was not auth_ack" }
    authAck.zeroize()
    check(pending.binding.sessionGeneration == session.generation)
    check(pending.binding.operation > 0)
    check(writer.borrowedInputs.all { bytes -> bytes.all { it == 0.toByte() } }) {
        "Session retained a borrowed plaintext frame after OrderedFrameWriter.send returned"
    }
    return PendingAuthAck(session, writer, secret, decisionSecret, readyCount, committedCount)
}

private fun checkTcpPeerCompletionGatesSubsequentIngress() {
    val writes = CopyOnWriteArrayList<ByteArray>()
    val helloWritten = CountDownLatch(1)
    val finalWriteEntered = CountDownLatch(1)
    val releaseFinalWrite = CountDownLatch(1)
    val fatal = CountDownLatch(1)
    val ready = AtomicInteger(0)
    val peer = TcpPeer(
        id = 9020,
        origin = ListenerOrigin.Wireless,
        remoteAddress = "127.0.0.1",
        socket = Socket(),
        writeOverride = { bytes ->
            val copy = bytes.copyOf()
            writes += copy
            val type = runCatching {
                JSONObject(String(controlPayload(copy), Charsets.UTF_8)).optString("type")
            }.getOrDefault("")
            if (type == "hello_ack") helloWritten.countDown()
            if (type == "auth_ack") {
                finalWriteEntered.countDown()
                check(releaseFinalWrite.await(1, TimeUnit.SECONDS))
            }
        },
    )
    val secret = ByteArray(32) { (it + 1).toByte() }
    val decisionSecret = secret.copyOf()
    val sourcePeerId = "android-async-source"
    val receiverPeerId = "android-async-receiver"
    val session = Session(peer, ListenerOrigin.Wireless, 9020, testCaps,
        "Async Receiver", receiverPeerId)
    session.trustGate = { _, _, _, _, _, _, settle ->
        settle(Session.TrustDecision.Steady(decisionSecret))
    }
    session.onAuthenticationReady = { true }
    session.onFatal = { fatal.countDown() }
    session.onReady = { ready.incrementAndGet() }
    val (sourcePrivateKey, sourcePublicKey) = AuthCrypto.newEphemeralKeyPair()
    try {
        val hello = SessionHelloMessage(
            kind = SessionHelloWireNative.KIND_HELLO, legacyRole = "mac", authVersion = 1,
            recordVersion = 1, frameMetaVersion = 2, peerId = sourcePeerId,
            platform = "android", deviceName = "Async Source", supportedRoles = setOf("host"),
            desiredRole = "host", projectionMode = "extend",
            caps = SessionHelloCaps(maxWidth = 1920, maxHeight = 1080, hidpi = true),
            enrollmentKey = sourcePublicKey,
        )
        session.onBytes(FrameCodec.encode(Channel.CONTROL, 0,
            checkNotNull(SessionHelloWireNative.encode(hello))))
        check(helloWritten.await(1, TimeUnit.SECONDS))
        val helloAckFrame = writes.first { frame -> runCatching {
            JSONObject(String(controlPayload(frame), Charsets.UTF_8)).optString("type") == "hello_ack"
        }.getOrDefault(false) }
        val helloAck = checkNotNull(SessionHelloWireNative.decode(controlPayload(helloAckFrame)))
        val receiverChallenge = checkNotNull(helloAck.challenge)
        val sourceChallenge = ByteArray(32) { 0x55.toByte() }
        val proof = AuthCrypto.createProof(secret, sourcePeerId, receiverPeerId, receiverChallenge)
        try {
            val auth = checkNotNull(AuthWireNative.encode(AuthWireMessage.Auth(proof, sourceChallenge)))
            val authFrame = FrameCodec.encode(Channel.CONTROL, 0, auth)
            auth.fill(0)
            session.onBytes(authFrame)
            authFrame.fill(0)
        } finally {
            proof.fill(0); sourceChallenge.fill(0); receiverChallenge.fill(0)
        }
        check(finalWriteEntered.await(1, TimeUnit.SECONDS))
        val capability = ("{\"type\":\"capability\",\"capabilityEnvelope\":{\"kind\":\"offer\"," +
            "\"generation\":\"41\",\"version\":1,\"capabilities\":\"66049\"," +
            "\"offererRole\":\"host\",\"selectorRole\":\"receiver\"," +
            "\"projection\":\"mirror\",\"transport\":\"tcp\"}}").toByteArray()
        val tail = FrameCodec.encode(Channel.CONTROL, 0, capability)
        capability.fill(0)
        session.onBytes(tail)
        tail.fill(0)
        check(fatal.count == 1L && ready.get() == 0) {
            "TcpPeer completion barrier released a later socket read before write completion"
        }
        releaseFinalWrite.countDown()
        check(fatal.await(1, TimeUnit.SECONDS) && session.runtimeBinding() == null &&
            decisionSecret.all { it == 0.toByte() }) {
            "staged plaintext tail did not fail closed after final ACK completion"
        }
    } finally {
        releaseFinalWrite.countDown()
        session.dispose(); peer.close()
        sourcePrivateKey.fill(0); sourcePublicKey.fill(0); secret.fill(0); decisionSecret.fill(0)
        writes.forEach { it.fill(0) }
    }
}

private fun checkAuthAckWaitsForMatchingWriterCompletion() {
    val harness = pendingAuthAck()
    try {
        val pending = checkNotNull(harness.writer.completedWrite)
        val baselineWrites = harness.writer.ordinaryFrames.size
        fun complete(operation: WriteOperationId, binding: WriteCompletionBinding) {
            pending.completion(WriteCompletion(operation, binding, WriteCompletionResult.Written))
        }

        complete(pending.operation, pending.binding.copy(sessionGeneration =
            pending.binding.sessionGeneration + 1))
        complete(pending.operation, pending.binding.copy(operation = pending.binding.operation + 1))
        complete(WriteOperationId(pending.operation.value + 1), pending.binding)
        check(harness.writer.ordinaryFrames.size == baselineWrites &&
            harness.readyCount.get() == 0 && harness.committedCount.get() == 0) {
            "mismatched auth_ack completion advanced the reducer"
        }

        complete(pending.operation, pending.binding)
        check(harness.readyCount.get() == 1 && harness.committedCount.get() == 1) {
            "matching auth_ack completion did not advance capability negotiation exactly once"
        }
        check(harness.session.artifactCountForTesting() == 0 &&
            harness.decisionSecret.all { it == 0.toByte() }) {
            "successful authentication retained its Kotlin secret artifacts"
        }
        val completedWrites = harness.writer.ordinaryFrames.size
        complete(pending.operation, pending.binding)
        check(harness.writer.ordinaryFrames.size == completedWrites &&
            harness.readyCount.get() == 1 && harness.committedCount.get() == 1) {
            "duplicate auth_ack completion advanced the reducer twice"
        }
        harness.session.dispose()
        complete(pending.operation, pending.binding)
        check(harness.writer.ordinaryFrames.size == completedWrites &&
            harness.readyCount.get() == 1 && harness.committedCount.get() == 1) {
            "late auth_ack completion mutated a disposed session"
        }
    } finally {
        harness.session.dispose()
        harness.secret.fill(0)
    }
}

private fun checkAuthAckWriteFailureIsTerminalAndDuplicateSafe() {
    val fatals = AtomicInteger(0)
    val closes = AtomicInteger(0)
    val harness = pendingAuthAck(fatals::incrementAndGet, closes::incrementAndGet)
    try {
        val pending = checkNotNull(harness.writer.completedWrite)
        pending.completion(WriteCompletion(
            pending.operation, pending.binding, WriteCompletionResult.Failed))
        check(fatals.get() == 1 && closes.get() == 1) {
            "failed auth_ack write did not terminate and release admission exactly once"
        }
        check(harness.session.artifactCountForTesting() == 0 &&
            harness.decisionSecret.all { it == 0.toByte() }) {
            "failed auth_ack write retained authentication artifacts"
        }
        check(harness.readyCount.get() == 0 && harness.committedCount.get() == 0)
        val terminalWrites = harness.writer.ordinaryFrames.size
        pending.completion(WriteCompletion(
            pending.operation, pending.binding, WriteCompletionResult.Written))
        check(fatals.get() == 1 && closes.get() == 1 &&
            harness.writer.ordinaryFrames.size == terminalWrites &&
            harness.readyCount.get() == 0 && harness.committedCount.get() == 0) {
            "late success revived a failed auth_ack operation"
        }
    } finally {
        harness.session.dispose()
        harness.secret.fill(0)
    }
}

private fun checkDuplicateEarlyAuthAckCompletionFailsClosed() {
    val fatals = AtomicInteger(0)
    val closes = AtomicInteger(0)
    val harness = pendingAuthAck(
        onFatal = fatals::incrementAndGet,
        onAdmissionRejected = closes::incrementAndGet,
        duplicateFinalBeforeReturn = true,
    )
    try {
        check(fatals.get() == 1 && closes.get() == 1 && harness.readyCount.get() == 0) {
            "duplicate completion before send() return did not fail closed"
        }
        check(harness.session.artifactCountForTesting() == 0 &&
            harness.decisionSecret.all { it == 0.toByte() })
    } finally {
        harness.session.dispose()
        harness.secret.fill(0)
    }
}

private fun checkLateTrustDecisionIsOverwritten() {
    val writer = ControlledFrameWriter()
    val session = Session(
        frameWriter = writer,
        listenerOrigin = ListenerOrigin.Wireless,
        ownerId = 992,
        caps = testCaps,
        deviceName = "Late Trust Receiver",
        peerId = "late-trust-receiver",
    )
    val settle = AtomicReference<((Session.TrustDecision) -> Unit)?>(null)
    session.trustGate = { _, _, _, _, _, _, callback -> settle.set(callback) }
    val (sourcePrivateKey, sourcePublicKey) = AuthCrypto.newEphemeralKeyPair()
    try {
        val hello = SessionHelloMessage(
            kind = SessionHelloWireNative.KIND_HELLO,
            legacyRole = "mac",
            authVersion = 1,
            recordVersion = 1,
            peerId = "late-trust-source",
            enrollmentKey = sourcePublicKey,
        )
        val payload = checkNotNull(SessionHelloWireNative.encode(hello))
        val frame = FrameCodec.encode(Channel.CONTROL, 0, payload)
        try { session.onBytes(frame) } finally { frame.fill(0); payload.fill(0) }
        check(settle.get() != null)
        session.dispose()
        val secret = ByteArray(32) { 3 }
        val privateKey = ByteArray(32) { 4 }
        val publicKey = ByteArray(65) { 5 }
        settle.get()?.invoke(Session.TrustDecision.Enroll(secret, privateKey, publicKey))
        check(secret.all { it == 0.toByte() } && privateKey.all { it == 0.toByte() } &&
            publicKey.all { it == 0.toByte() } && session.artifactCountForTesting() == 0) {
            "late trust callback retained transferred enrollment buffers"
        }
    } finally {
        sourcePrivateKey.fill(0)
        sourcePublicKey.fill(0)
        session.dispose()
    }
}

private fun checkPeerCompletionFollowsFullWriteAndFlush() {
    val writeEntered = CountDownLatch(1)
    val releaseFlush = CountDownLatch(1)
    val completed = CountDownLatch(1)
    val observed = AtomicReference<WriteCompletion?>()
    val released = CopyOnWriteArrayList<ByteArray>()
    val peer = TcpPeer(
        id = 9002,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = Socket(),
        writeOverride = {
            writeEntered.countDown()
            check(releaseFlush.await(1, TimeUnit.SECONDS))
        },
        onOwnedBytesReleased = { released += it },
    )
    try {
        val binding = WriteCompletionBinding(701, 17)
        val operation = checkNotNull(peer.send("auth-ack".toByteArray(), binding) {
            observed.set(it)
            completed.countDown()
        })
        check(writeEntered.await(1, TimeUnit.SECONDS))
        check(completed.count == 1L) { "completion fired before full write/flush returned" }
        releaseFlush.countDown()
        check(completed.await(1, TimeUnit.SECONDS))
        check(observed.get() == WriteCompletion(operation, binding, WriteCompletionResult.Written))
        check(released.size == 1 && released.single().all { it == 0.toByte() }) {
            "successful writer retained its outbound plaintext copy"
        }
    } finally {
        releaseFlush.countDown()
        peer.close()
    }
}

private fun checkPeerPartialWriteCrashFailsAndCancelsExactlyOnce() {
    val writeEntered = CountDownLatch(1)
    val releaseCrash = CountDownLatch(1)
    val completed = CountDownLatch(2)
    val completions = CopyOnWriteArrayList<WriteCompletion>()
    val completionsAfterPhysicalClose = AtomicInteger(0)
    val throwingLifecycleCallbacks = AtomicInteger(0)
    val partialBytes = CopyOnWriteArrayList<Byte>()
    val released = CopyOnWriteArrayList<ByteArray>()
    val socket = Socket()
    val peer = TcpPeer(
        id = 9003,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = socket,
        log = { throw AssertionError("synthetic transport logger failure") },
        writeOverride = { bytes ->
            writeEntered.countDown()
            check(releaseCrash.await(1, TimeUnit.SECONDS))
            partialBytes += bytes.take(3)
            throw AssertionError("injected writer crash after partial write")
        },
        onOwnedBytesReleased = { released += it },
    )
    peer.onFinished = {
        throwingLifecycleCallbacks.incrementAndGet()
        throw AssertionError("synthetic onFinished failure")
    }
    peer.onClosed = {
        throwingLifecycleCallbacks.incrementAndGet()
        throw AssertionError("synthetic onClosed failure")
    }
    val firstBinding = WriteCompletionBinding(801, 18)
    val secondBinding = WriteCompletionBinding(802, 18)
    val first = checkNotNull(peer.send("auth-ack-one".toByteArray(), firstBinding) {
        if (socket.isClosed) completionsAfterPhysicalClose.incrementAndGet()
        completions += it; completed.countDown()
    })
    check(writeEntered.await(1, TimeUnit.SECONDS))
    val second = checkNotNull(peer.send("queued-after-auth".toByteArray(), secondBinding) {
        if (socket.isClosed) completionsAfterPhysicalClose.incrementAndGet()
        completions += it; completed.countDown()
    })
    releaseCrash.countDown()
    check(completed.await(1, TimeUnit.SECONDS)) { "writer crash did not settle pending writes" }
    check(partialBytes.isNotEmpty()) { "partial-write fault was not injected" }
    check(completions.count { it.writeOperation == first &&
        it.result == WriteCompletionResult.Failed } == 1)
    check(completions.count { it.writeOperation == second &&
        it.result == WriteCompletionResult.Closed } == 1)
    check(completionsAfterPhysicalClose.get() == 2) {
        "terminal completion escaped before the physical socket was closed"
    }
    check(throwingLifecycleCallbacks.get() == 2) {
        "throwing lifecycle callback prevented the remaining terminal observers"
    }
    Thread.sleep(20)
    check(completions.groupingBy { it.writeOperation }.eachCount().values.all { it == 1 }) {
        "writer crash delivered a duplicate completion: $completions"
    }
    check(released.size == 2 && released.all { bytes -> bytes.all { it == 0.toByte() } }) {
        "failed/invalidation writer retained outbound copies"
    }
    peer.close()
}

private fun checkPeerCloseCancelsInFlightAndQueuedWritesExactlyOnce() {
    val writeEntered = CountDownLatch(1)
    val releaseWrite = CountDownLatch(1)
    val completed = CountDownLatch(2)
    val completions = CopyOnWriteArrayList<WriteCompletion>()
    val released = CopyOnWriteArrayList<ByteArray>()
    val inFlightBytes = AtomicReference<ByteArray?>()
    val socket = Socket()
    val peer = TcpPeer(
        id = 9004,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = socket,
        writeOverride = { bytes ->
            inFlightBytes.set(bytes)
            writeEntered.countDown()
            while (releaseWrite.count > 0) {
                try { releaseWrite.await() } catch (_: InterruptedException) {}
            }
        },
        onOwnedBytesReleased = { released += it },
    )
    val first = checkNotNull(peer.send("auth-ack-in-flight".toByteArray(),
        WriteCompletionBinding(901, 19)) { completions += it; completed.countDown() })
    check(writeEntered.await(1, TimeUnit.SECONDS))
    val second = checkNotNull(peer.send("auth-ack-queued".toByteArray(),
        WriteCompletionBinding(902, 19)) { completions += it; completed.countDown() })
    peer.close()
    check(socket.isClosed) { "close completion ran before the physical socket was closed" }
    waitFor { completions.size == 1 }
    check(completions.single().writeOperation == second &&
        completions.single().result == WriteCompletionResult.Closed) {
        "close did not cancel only the queued operation before in-flight I/O returned: $completions"
    }
    check(completions.none { it.writeOperation == first }) {
        "in-flight completion was reported before write/flush returned: $completions"
    }
    check(checkNotNull(inFlightBytes.get()).any { it != 0.toByte() }) {
        "close raced the blocked writer by overwriting in-flight bytes"
    }
    check(released.size == 1 && released.single().all { it == 0.toByte() }) {
        "queued bytes were not released immediately on close"
    }
    releaseWrite.countDown()
    check(completed.await(1, TimeUnit.SECONDS)) {
        "in-flight close did not settle after the writer returned"
    }
    waitFor { released.size == 2 }
    Thread.sleep(20)
    check(completions.map { it.writeOperation }.toSet() == setOf(first, second) &&
        completions.all { it.result == WriteCompletionResult.Closed }) {
        "close delivered missing, duplicate, or successful completion: $completions"
    }
    check(released.size == 2 && released.all { bytes -> bytes.all { it == 0.toByte() } }) {
        "close retained an in-flight or queued outbound copy"
    }
}

private fun checkCloseAfterWritesIdentifierExhaustionFailsClosed() {
    val writeEntered = CountDownLatch(1)
    val releaseWrite = CountDownLatch(1)
    val closed = CountDownLatch(1)
    val released = CopyOnWriteArrayList<ByteArray>()
    val inFlight = AtomicReference<ByteArray?>()
    val peer = TcpPeer(
        id = 9006,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = Socket(),
        writeOverride = { bytes ->
            inFlight.set(bytes)
            writeEntered.countDown()
            while (releaseWrite.count > 0) {
                try { releaseWrite.await() } catch (_: InterruptedException) {}
            }
        },
        onOwnedBytesReleased = { released += it },
        initialWriteOperationForTesting = Long.MAX_VALUE,
    )
    peer.onClosed = { closed.countDown() }
    try {
        val last = checkNotNull(peer.send("last-write-id".toByteArray()))
        check(last.value == Long.MAX_VALUE && writeEntered.await(1, TimeUnit.SECONDS))
        peer.closeAfterWrites()
        check(closed.await(1, TimeUnit.SECONDS)) {
            "closeAfterWrites identifier exhaustion left the connection open"
        }
        check(peer.send("must-reject".toByteArray()) == null)
        check(checkNotNull(inFlight.get()).any { it != 0.toByte() })
        releaseWrite.countDown()
        waitFor { released.size == 1 }
        check(released.single().all { it == 0.toByte() })
    } finally {
        releaseWrite.countDown()
        peer.close()
    }
}

private fun checkPeerIncomingCallbackCopyIsOverwritten() {
    val server = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
    val client = Socket("127.0.0.1", server.localPort)
    val accepted = server.accept()
    val delivered = CountDownLatch(1)
    val callbackBytes = AtomicReference<ByteArray?>()
    val peer = TcpPeer(
        id = 9005,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = accepted,
    )
    peer.onBytes = { bytes ->
        callbackBytes.set(bytes)
        check(bytes.contentEquals("incoming-auth-bytes".toByteArray()))
        delivered.countDown()
    }
    try {
        peer.startReading()
        client.getOutputStream().apply { write("incoming-auth-bytes".toByteArray()); flush() }
        check(delivered.await(1, TimeUnit.SECONDS)) { "incoming callback was not invoked" }
        waitFor { callbackBytes.get()?.all { it == 0.toByte() } == true }
    } finally {
        peer.close()
        client.close()
        server.close()
    }
}

private fun controlPayload(frameBytes: ByteArray): ByteArray {
    val decoder = FrameDecoder()
    return try {
        val frame = decoder.push(frameBytes).single()
        check(frame.channel == Channel.CONTROL.value)
        frame.payload
    } finally {
        decoder.close()
    }
}

private fun checkReceiverProgressIsReplaceableAndLowPriority() {
    val firstWriteEntered = CountDownLatch(1)
    val releaseFirstWrite = CountDownLatch(1)
    val allWrites = CountDownLatch(3)
    val writes = CopyOnWriteArrayList<String>()
    val released = CopyOnWriteArrayList<ByteArray>()
    val peer = TcpPeer(
        id = 9001,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = Socket(),
        writeOverride = { bytes ->
            val value = String(bytes, Charsets.UTF_8)
            if (value == "reliable-1") {
                firstWriteEntered.countDown()
                check(releaseFirstWrite.await(1, TimeUnit.SECONDS))
            }
            writes += value
            allWrites.countDown()
        },
        onOwnedBytesReleased = { released += it },
    )
    val submitted = CopyOnWriteArrayList<String>()
    fun submit(draft: ByteArray): Boolean {
        check(firstWriteEntered.count == 0L)
        submitted += String(draft, Charsets.UTF_8)
        return peer.trySend(draft)
    }
    try {
        check(peer.trySend("reliable-1".toByteArray()))
        check(firstWriteEntered.await(1, TimeUnit.SECONDS))
        check(peer.trySendReceiverProgress("progress-old".toByteArray(), ::submit))
        check(peer.trySendReceiverProgress("progress-new".toByteArray(), ::submit))
        check(peer.trySend("reliable-2".toByteArray()))
        check(submitted.isEmpty()) { "a replaceable progress draft was sealed before drain" }
        releaseFirstWrite.countDown()
        check(allWrites.await(1, TimeUnit.SECONDS)) { "writer did not drain bounded queue" }
        check(writes == listOf("reliable-1", "reliable-2", "progress-new")) {
            "progress was not replaceable low-priority CONTROL: $writes"
        }
    } finally {
        peer.close()
    }
    check(!peer.trySendReceiverProgress("late".toByteArray(), ::submit)) {
        "closed peer admitted stale receiver progress"
    }
    check(submitted == listOf("progress-new")) { "replaced progress reached the session: $submitted" }
    // Two raw drafts and three final FIFO records must be released.
    // writeOverride signals before the writer retires and wipes the last in-flight copy.
    waitFor { released.size == 5 }
    check(released.size == 5 && released.all { bytes -> bytes.all { it == 0.toByte() } }) {
        "progress replacement or reliable drain retained an outbound copy"
    }
}

private fun checkProgressSubmissionOutsideQueueLock() {
    val started = CountDownLatch(1)
    val resume = CountDownLatch(1)
    val reliableAdmitted = CountDownLatch(1)
    val writes = CopyOnWriteArrayList<String>()
    val released = CopyOnWriteArrayList<ByteArray>()
    val peer = TcpPeer(
        id = 9002,
        origin = ListenerOrigin.Wired,
        remoteAddress = "127.0.0.1",
        socket = Socket(),
        writeOverride = { writes += String(it, Charsets.UTF_8) },
        onOwnedBytesReleased = { released += it },
    )
    try {
        check(peer.trySendReceiverProgress("draft".toByteArray()) { payload ->
            started.countDown()
            check(resume.await(3, TimeUnit.SECONDS))
            peer.trySend(payload)
        })
        check(started.await(1, TimeUnit.SECONDS))
        val control = thread(isDaemon = true) {
            if (peer.trySend("control".toByteArray())) reliableAdmitted.countDown()
        }
        check(reliableAdmitted.await(1, TimeUnit.SECONDS)) {
            "progress called the session while owning the TCP queue lock"
        }
        resume.countDown()
        control.join(1_000)
        waitFor { writes.size == 2 && released.size == 3 }
        check(writes == listOf("control", "draft"))
        check(released.all { bytes -> bytes.all { it == 0.toByte() } })
    } finally {
        resume.countDown()
        peer.close()
    }
}

private fun checkWiredRecoversAfterInitialBindFailure() {
    val firstBindFailed = CountDownLatch(1)
    val wiredListening = CountDownLatch(1)
    val listeners = ReceiverListeners(
        onPeer = { peer -> peer.close() },
    )
    val occupiedPort = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    listeners.onListenFailed = { route, _, _, address ->
        if (route == ListenerRoute.Wired) {
            check(address == "127.0.0.1") { "wired listener failed on unexpected address: $address" }
            firstBindFailed.countDown()
        }
    }
    listeners.onListening = { route, _, _, _, actualPort ->
        if (route == ListenerRoute.Wired) {
            check(actualPort == occupiedPort.localPort) {
                "wired listener rebound to the wrong port: $actualPort"
            }
            wiredListening.countDown()
        }
    }

    try {
        listeners.start(
            ListenerRoute.Wired, 1, 0, "127.0.0.1", occupiedPort.localPort, 1,
        )
        check(firstBindFailed.await(1, TimeUnit.SECONDS)) {
            "wired listener did not report the occupied-port bind failure"
        }
        occupiedPort.close()

        listeners.start(
            ListenerRoute.Wired, 2, 0, "127.0.0.1", occupiedPort.localPort, 1,
        )
        check(wiredListening.await(1, TimeUnit.SECONDS)) {
            "wired listener stayed unavailable after its initial bind failure"
        }
    } finally {
        try { occupiedPort.close() } catch (_: Exception) {}
        listeners.stopAll()
    }
}

private fun checkWiredSurvivesLanRestarts() {
    val firstPeers = CountDownLatch(2)
    val peerIds = CopyOnWriteArrayList<Int>()
    val origins = CopyOnWriteArrayList<ListenerOrigin>()
    val wiredListening = CountDownLatch(1)
    val wiredPort = AtomicInteger(0)
    val lanPort = AtomicInteger(0)
    val lanListening = AtomicReference(CountDownLatch(1))
    val listeners = ReceiverListeners(
        onPeer = { peer ->
            peerIds += peer.id
            origins += peer.origin
            firstPeers.countDown()
            peer.close()
        },
        log = { println("listener-check: $it") },
    )
    val occupiedLanPort = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    listeners.onListening = { route, _, _, _, actualPort ->
        if (route == ListenerRoute.Wired) {
            wiredPort.set(actualPort)
            wiredListening.countDown()
        } else {
            lanPort.set(actualPort)
            lanListening.get().countDown()
        }
    }

    try {
        listeners.start(ListenerRoute.Wired, 1, 0, "127.0.0.1", 0, 1)
        check(wiredListening.await(1, TimeUnit.SECONDS)) { "wired listener did not bind" }
        listeners.start(
            ListenerRoute.Wireless, 2, 1, "127.0.0.1", occupiedLanPort.localPort, 8,
        )
        check(lanListening.get().await(1, TimeUnit.SECONDS)) { "LAN listener did not bind" }
        check(lanPort.get() in (occupiedLanPort.localPort + 1)..(occupiedLanPort.localPort + 7)) {
            "LAN did not report a fallback port: occupied=${occupiedLanPort.localPort} actual=${lanPort.get()}"
        }
        occupiedLanPort.close()

        Socket("127.0.0.1", wiredPort.get()).close()
        Socket("127.0.0.1", lanPort.get()).close()
        check(firstPeers.await(1, TimeUnit.SECONDS)) { "dual listeners did not produce peers" }
        check(peerIds.toSet().size == 2) { "owner IDs collided across listeners: $peerIds" }
        check(origins.containsAll(listOf(ListenerOrigin.Wired, ListenerOrigin.Wireless))) {
            "listener origins were not preserved: $origins"
        }

        listeners.stop(ListenerRoute.Wireless, 2)
        Socket("127.0.0.1", wiredPort.get()).close()

        lanListening.set(CountDownLatch(1))
        listeners.start(ListenerRoute.Wireless, 3, 2, "127.0.0.1", lanPort.get(), 8)
        check(lanListening.get().await(1, TimeUnit.SECONDS)) { "LAN listener did not restart" }
        Socket("127.0.0.1", wiredPort.get()).close()
    } finally {
        try { occupiedLanPort.close() } catch (_: Exception) {}
        listeners.stopAll()
    }
}

private fun checkSilentPeerDoesNotBlockAccept() {
    val accepted = CountDownLatch(2)
    val peers = CopyOnWriteArrayList<TcpPeer>()
    val harness = ListenerHarness { peer ->
        peers += peer
        accepted.countDown()
    }
    val first = Socket("127.0.0.1", harness.port)
    val second = Socket("127.0.0.1", harness.port)
    try {
        check(accepted.await(1, TimeUnit.SECONDS)) { "accept loop blocked by first silent peer" }
        check(peers.map { it.id }.toSet().size == 2) { "peer IDs are not unique" }
        check(peers.all { it.origin == ListenerOrigin.Wired }) { "listener origin was not preserved" }
    } finally {
        first.close()
        second.close()
        harness.close()
    }
}

private val pairedSecret = ByteArray(32) { (it + 1).toByte() }

private fun pairedHost() = ReceiverSessionHost(
    testCaps, "Test Pad", "pad-peer",
    intentProductProfileV2 = ProductPolicy.intentProductProfileV2,
    trustGate = { _, _, wired, _, _, _, settle ->
        check(wired) { "fixture must exercise loopback admission" }
        settle(Session.TrustDecision.Steady(pairedSecret.copyOf()))
    },
)

private fun pairedSource(
    port: Int, id: String, control: Boolean = false,
    input: StandardSourceInputControlPort = StandardSourceInputControlPort(),
) = StandardSourceSessionDriver(
    localPeerId = id, deviceName = "Paired source",
    endpoint = StandardSourceEndpoint("127.0.0.1", port),
    sourceProfile = ProductPolicy.sourceWorkspaceProfileV2(controlOptIn = control),
    inputControl = input,
    store = object : PairSecretStore {
        override fun secret(peerId: String) = pairedSecret.copyOf().takeIf { peerId == "pad-peer" }
        override fun storeIfAbsent(secret: ByteArray, peerId: String): PairSecretWriteResult =
            error("steady connection unexpectedly enrolled")
        override fun remove(peerId: String) = error("unexpected removal")
    },
)

private fun sendAnchor(source: StandardSourceSessionDriver) {
    val configured = CountDownLatch(1)
    check(source.beginMedia(9, StandardSourceVideoConfiguration(640, 480, 30), configured::countDown))
    check(configured.await(2, TimeUnit.SECONDS))
    check(source.submitMedia(StandardEncodedAccessUnit(
        byteArrayOf(0, 0, 0, 1, 0x65, 0x11), true, presentationTimeUs = 7_000,
    )))
    waitFor(3_000) { source.snapshot().phase == StandardSourceSessionPhase.Streaming }
}

private fun checkSilentPeerDoesNotBlockAuthenticatedPeer() {
    val activeVideo = CountDownLatch(1)
    val borrowedVideo = AtomicReference<ByteArray?>()
    val peers = CopyOnWriteArrayList<TcpPeer>()
    val host = pairedHost()
    val videoPayload = byteArrayOf(0, 0, 0, 1, 0x65, 0x11)
    host.onVideo = { frame ->
        borrowedVideo.set(frame.payload)
        if (frame.payload.contentEquals(videoPayload) && frame.isKeyframe &&
            frame.sourceFrameId > 0 && frame.streamEpoch == 9L) activeVideo.countDown()
        false
    }
    val harness = ListenerHarness { peer -> peers += peer; host.accept(peer) }
    val silent = Socket("127.0.0.1", harness.port)
    val source = pairedSource(harness.port, "mac-legit")
    try {
        waitFor { host.pendingIds().size == 1 }
        source.start()
        waitFor(5_000) { source.snapshot().phase == StandardSourceSessionPhase.Ready &&
            host.activeBinding()?.inputPolicy == IntentV2InputPolicy.ViewOnly }
        check(host.pendingIds() == listOf(peers[0].id))
        silent.close()
        waitFor { host.pendingIds().isEmpty() }
        check(host.activePeerId() == peers[1].id)
        val generation = checkNotNull(host.activeBinding()).generation
        check(!host.setInputEnabled(generation, true))
        check(host.controlGeneration == 0L && host.inputGeneration == 0L)
        check(!host.trySendInput(generation, Channel.INPUT.value, 0, byteArrayOf(1)))
        check(!host.trySendInput(generation, Channel.CONTROL.value, 0,
            checkNotNull(ControlEnvelopeNative.encodeText("local only"))))
        sendAnchor(source)
        check(activeVideo.await(2, TimeUnit.SECONDS))
        waitFor { borrowedVideo.get()?.all { it == 0.toByte() } == true }
    } finally {
        silent.close()
        source.close()
        harness.close()
        host.dispose()
    }
}

private fun checkAuthenticationRaceAcknowledgesOneWinner() {
    val ready = AtomicInteger(0)
    val host = pairedHost()
    host.onAuthorized = { active, _ -> if (active) ready.incrementAndGet() }
    val harness = ListenerHarness(host::accept)
    val sources = listOf("mac-1", "mac-2").map { pairedSource(harness.port, it) }
    try {
        val start = CountDownLatch(1)
        sources.forEach { source ->
            thread(isDaemon = true) { start.await(); source.start() }
        }
        start.countDown()
        waitFor(5_000) {
            val phases = sources.map { it.snapshot().phase }
            phases.count { it == StandardSourceSessionPhase.Ready } == 1 &&
                phases.count { it == StandardSourceSessionPhase.Failed } == 1
        }
        // The source queues Commit before the receiver processes it. Wait for the
        // receiver's own Ready callback, then assert the sole surviving owner.
        waitFor { ready.get() > 0 && host.pendingIds().isEmpty() }
        check(ready.get() == 1 && host.activeBinding()?.activeOwnerCount == 1)
    } finally {
        sources.forEach { it.close() }
        harness.close()
        host.dispose()
    }
}

private fun checkWiredRejectsLegacyAndUnnegotiatedInput() {
    val host = pairedHost()
    val harness = ListenerHarness(host::accept)
    try {
        Socket("127.0.0.1", harness.port).use { socket ->
            socket.getOutputStream().apply { write(helloFrame("unpaired-source")); flush() }
            check(readControl(socket).optString("type") == "error")
        }
        waitFor { host.pendingIds().isEmpty() }
        check(host.activePeerId() == -1 && !host.setInputEnabled(0, true))
        val text = checkNotNull(ControlEnvelopeNative.encodeText("private"))
        val reset = checkNotNull(InputOwnershipNative.nativeEncodeInputReset("right_alt"))
        for (policy in listOf(null, IntentV2InputPolicy.ViewOnly, IntentV2InputPolicy.RequestControl)) {
            check(!receiverApplicationFrameAllowed(policy, Channel.INPUT.value, byteArrayOf(1)))
            check(!receiverApplicationFrameAllowed(policy, Channel.CONTROL.value, text))
            check(!receiverApplicationFrameAllowed(policy, Channel.CONTROL.value, reset))
        }
        check(receiverApplicationFrameAllowed(IntentV2InputPolicy.RemoteControl, Channel.CONTROL.value, text))
    } finally {
        harness.close()
        host.dispose()
    }
}

private fun checkWiredReceiverSealsApplicationInputAfterReady() {
    val host = pairedHost()
    val harness = ListenerHarness(host::accept)
    val events = CopyOnWriteArrayList<InputEvent>()
    val resets = CopyOnWriteArrayList<String>()
    val input = StandardSourceInputControlPort({ events += it; true }, { resets += it })
    val source = pairedSource(harness.port, "wired-source", control = true, input = input)
    val event = InputEvent(type = InputType.KEY_DOWN.value, timestampMs = 1, keyCode = 29)
    val payload = InputCodec.encode(event)
    try {
        source.start()
        waitFor(5_000) { source.snapshot().phase == StandardSourceSessionPhase.Ready &&
            host.controlGeneration > 0L }
        val generation = host.controlGeneration
        check(host.inputGeneration == 0L)
        check(!host.setInputEnabled(generation + 1, true))
        check(!host.trySendInput(generation, Channel.INPUT.value, 0, payload))
        check(host.setInputEnabled(generation, true))
        check(!host.trySendInput(generation + 1, Channel.INPUT.value, 0, payload))
        sendAnchor(source)
        check(host.trySendInput(generation, Channel.INPUT.value, 0, payload))
        waitFor { events.singleOrNull()?.keyCode == event.keyCode }
        check(host.setInputEnabled(generation, false))
        check(!host.trySendInput(generation, Channel.INPUT.value, 0, payload))
        check(host.sendInputReset(generation, "right_alt"))
        waitFor { "right_alt" in resets }
        source.close()
        waitFor { host.activePeerId() == -1 }
        check(!host.setInputEnabled(generation, true))
        check(!host.sendInputReset(generation, "right_alt"))
    } finally {
        payload.fill(0)
        source.close()
        harness.close()
        host.dispose()
    }
}

private class ListenerHarness(onPeer: (TcpPeer) -> Unit) {
    private val listening = CountDownLatch(1)
    private val boundPort = AtomicInteger(0)
    private val failure = AtomicReference<String?>(null)
    private val server = TcpServerTransport().apply {
        onListening = { _, actualPort ->
            boundPort.set(actualPort)
            listening.countDown()
        }
        onListenFailed = { address, port ->
            failure.set("$address:$port")
            listening.countDown()
        }
        this.onPeer = onPeer
        start("127.0.0.1", 0, ListenerOrigin.Wired)
    }

    val port: Int
        get() {
            check(listening.await(1, TimeUnit.SECONDS) && boundPort.get() > 0) {
                "listener did not bind: ${failure.get() ?: "timeout"}"
            }
            return boundPort.get()
        }

    fun close() = server.stop()
}

private fun helloFrame(peerId: String): ByteArray {
    val hello = JSONObject()
        .put("type", "hello")
        .put("peerId", peerId)
        .put("deviceName", peerId)
    return FrameCodec.encode(Channel.CONTROL, 0, hello.toString().toByteArray(Charsets.UTF_8))
}

private fun readControl(socket: Socket): JSONObject {
    socket.soTimeout = 1_000
    val decoder = FrameDecoder()
    val buffer = ByteArray(8 * 1024)
    while (true) {
        val count = socket.getInputStream().read(buffer)
        check(count > 0) { "socket closed before CONTROL response" }
        val frame = decoder.push(buffer.copyOf(count)).firstOrNull() ?: continue
        check(frame.channel == Channel.CONTROL.value) { "expected CONTROL, got ${frame.channel}" }
        return JSONObject(String(frame.payload, Charsets.UTF_8))
    }
}

private fun waitFor(timeoutMs: Long = 1_000, predicate: () -> Boolean) {
    val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
    while (!predicate() && System.nanoTime() < deadline) Thread.sleep(1)
    check(predicate()) { "condition not met within ${timeoutMs}ms" }
}
