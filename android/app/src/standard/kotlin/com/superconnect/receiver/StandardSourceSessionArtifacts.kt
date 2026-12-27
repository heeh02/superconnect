package com.superconnect.receiver
import com.superconnect.protocol.Channel

internal class StandardSourceSessionIdentifierSpaceExhausted : IllegalStateException(
    "receiver-progress session generation exhausted",
)

internal fun standardSourceRequireReceiverProgressGeneration(reducer: SessionReducer) {
    if (reducer.generation in 1..0xffff_ffffL) return
    reducer.close()
    throw StandardSourceSessionIdentifierSpaceExhausted()
}

internal sealed interface StandardSourceSessionArtifact {
    /** Owner-held authentication material. Callers may borrow it but must never retain or wipe it. */
    class SensitiveBytes internal constructor(val value: ByteArray) : StandardSourceSessionArtifact
    class EnrollmentKey(
        val privateKey: ByteArray,
        val publicKey: ByteArray,
    ) : StandardSourceSessionArtifact
}

internal data class StandardSourceEnrollmentOpen(val operation: Long, val peerKey: Long)

/**
 * The sole owner of every Kotlin authentication buffer used by a Standard source session.
 *
 * [takeBytes] and the constructor consume their arrays. [putCopy] leaves its input with the caller.
 * Borrowed arrays are valid only until the next remove/clear/close and must never escape the
 * session dispatch lock. Every release path overwrites the owned storage before dropping it.
 */
internal class StandardSourceSessionArtifactOwner(
    enrollment: StandardSourceSessionArtifact.EnrollmentKey,
) : AutoCloseable {
    private val values = mutableMapOf<Long, StandardSourceSessionArtifact>(1L to enrollment)
    private var next = 100L
    private var closed = false

    fun takeBytes(value: ByteArray): Long {
        if (closed || next == Long.MAX_VALUE) {
            value.fill(0)
            check(!closed) { "source artifact owner is closed" }
            error("source artifact identifiers exhausted")
        }
        val id = next++
        values[id] = StandardSourceSessionArtifact.SensitiveBytes(value)
        return id
    }

    fun putCopy(value: ByteArray): Long = takeBytes(value.copyOf())

    fun borrowBytes(id: Long): ByteArray? =
        (values[id] as? StandardSourceSessionArtifact.SensitiveBytes)?.value

    fun borrowEnrollment(id: Long) = values[id] as? StandardSourceSessionArtifact.EnrollmentKey

    fun remove(id: Long) {
        values.remove(id)?.zeroize()
    }

    fun clear() {
        values.values.forEach { it.zeroize() }
        values.clear()
    }

    override fun close() {
        if (closed) return
        closed = true
        clear()
    }

    fun size(): Int = values.size

    private fun StandardSourceSessionArtifact.zeroize() {
        when (this) {
            is StandardSourceSessionArtifact.SensitiveBytes -> value.fill(0)
            is StandardSourceSessionArtifact.EnrollmentKey -> {
                privateKey.fill(0)
                publicKey.fill(0)
            }
        }
    }
}

internal fun StandardSourceSessionArtifactOwner.takeOpenedPairSecret(
    crypto: StandardSourceAuthCrypto,
    localPrivateKey: ByteArray,
    peerPublicKey: ByteArray,
    message: AuthWireMessage.PairSecret,
): Long {
    val pairKey = crypto.derivePairKey(localPrivateKey, peerPublicKey, message.pairingSalt)
    return try {
        takeBytes(crypto.openPairSecret(message.sealedSecret, pairKey, message.aeadNonce))
    } finally {
        pairKey.fill(0)
    }
}

internal fun StandardSourceSessionArtifactOwner.takeAuthProof(
    crypto: StandardSourceAuthCrypto,
    secret: ByteArray,
    localPeerId: String,
    remotePeerId: String,
    challenge: ByteArray,
): Pair<Long, Long> {
    var proof: ByteArray? = null
    var localChallenge: ByteArray? = null
    var proofArtifact = 0L
    return try {
        proof = crypto.createProof(secret, localPeerId, remotePeerId, challenge)
        localChallenge = crypto.randomBytes(32)
        proofArtifact = takeBytes(checkNotNull(proof)); proof = null
        val challengeArtifact = takeBytes(checkNotNull(localChallenge)); localChallenge = null
        proofArtifact to challengeArtifact
    } catch (error: Throwable) {
        if (proofArtifact != 0L) remove(proofArtifact)
        throw error
    } finally {
        localChallenge?.fill(0)
        proof?.fill(0)
    }
}

internal fun standardSourceConsumeAuthWire(payload: ByteArray, consume: (AuthWireMessage) -> Unit): Boolean {
    val message = AuthWireNative.decode(payload) ?: return false
    try { consume(message) } finally { message.zeroize() }
    return true
}

internal fun standardSourceConsumeHelloWire(payload: ByteArray, consume: (SessionHelloMessage) -> Unit): Boolean {
    val message = SessionHelloWireNative.decode(payload) ?: return false
    try { consume(message) } finally {
        message.enrollmentKey?.fill(0); message.challenge?.fill(0)
    }
    return true
}

internal fun standardSourceFailureForFatal(reason: Int): StandardSourceSessionFailure = when (reason) {
    1, 2, 3, 4, 6 -> StandardSourceSessionFailure.AuthenticationRejected
    7 -> StandardSourceSessionFailure.Timeout
    9, 10 -> StandardSourceSessionFailure.Network
    12 -> StandardSourceSessionFailure.ProtocolIncompatible
    else -> StandardSourceSessionFailure.ProtocolIncompatible
}

internal fun standardSourceFatalMessage(reason: Int, existing: String?): String = existing ?: when (reason) {
    1 -> "authentication required"
    2 -> "authentication failed"
    3 -> "unexpected reenrollment"
    4 -> "credential unavailable"
    5 -> "capability intent commit failed"
    7 -> "session handshake timed out"
    9 -> "transport failed"
    12 -> "protocol violation"
    else -> "session failed"
}

internal fun standardSourceExactPositiveLong(value: Any?): Long? {
    val number = value as? Number ?: return null
    val result = number.toLong()
    return result.takeIf { result > 0 && number.toDouble() == result.toDouble() }
}

internal fun standardSourcePeerErrorFailure(reason: Int): StandardSourceSessionFailure =
    if (reason == ControlEnvelopeErrorReason.SessionBusy ||
        reason == ControlEnvelopeErrorReason.SessionCapacity) {
        StandardSourceSessionFailure.Network
    } else StandardSourceSessionFailure.ProtocolIncompatible

internal typealias StandardSourceFrameEncoder = (Int, Int, ByteArray) -> ByteArray

/** Called after the transport has acquired its write turn. Both arguments are borrowed.
 * A recovery anchor and its IDR stay adjacent in the same physical write. */
internal fun <T> withSourceControlFrame(
    payload: ByteArray,
    followingVideo: ByteArray?,
    frame: StandardSourceFrameEncoder,
    write: (ByteArray) -> T,
): T {
    val control = frame(Channel.CONTROL.value, 0, payload)
    try {
        if (followingVideo == null) return write(control)
        val combined = control + followingVideo
        return try { write(combined) } finally { combined.fill(0) }
    } finally { control.fill(0) }
}

/** Consumes [value] once the synchronous write is complete. */
internal fun StandardSourceDialTransport.sendSourceControl(
    value: ByteArray,
    framePayload: StandardSourceFrameEncoder,
): Boolean = try {
    trySendControl(value, null, framePayload)
} finally { value.fill(0) }

/** The priority slot must copy the unframed payload before returning. */
internal fun StandardSourceDialTransport.sendSourcePriorityControl(
    value: ByteArray,
    framePayload: StandardSourceFrameEncoder,
): Boolean = try {
    trySendPriorityControl(value, framePayload)
} finally { value.fill(0) }

internal fun standardSourceSendHeartbeat(
    sequence: Long,
    allowed: Boolean,
    transport: StandardSourceDialTransport,
    sealFrame: (Int, Int, ByteArray) -> ByteArray,
    failed: () -> Unit,
): Boolean {
    val sent = allowed && SessionControlNative.nativeEncode(SessionControlNative.KIND_PING,
        SessionControlNative.FIELD_T0, sequence,
        (System.nanoTime() / 1_000).coerceAtLeast(1), 0, 0)?.let {
        transport.sendSourcePriorityControl(it, sealFrame)
    } == true
    if (allowed && !sent) failed()
    return sent
}
