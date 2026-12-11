package com.superconnect.receiver

import java.math.BigInteger
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.charset.StandardCharsets
import java.security.MessageDigest
import java.security.interfaces.ECPublicKey

/** Owned proof bytes; callers must close after the HTTP effect has copied them. */
internal class CommercialDeviceProof(
    val publicKeySEC1: ByteArray,
    val signatureDER: ByteArray,
) : AutoCloseable {
    init {
        require(publicKeySEC1.size == 65 && publicKeySEC1[0] == 0x04.toByte())
        require(signatureDER.isNotEmpty() && signatureDER.size <= 80)
    }

    override fun close() {
        publicKeySEC1.fill(0)
        signatureDER.fill(0)
    }
}

internal object CommercialDeviceKeyMaterial {
    fun publicKeySEC1(key: ECPublicKey): ByteArray = publicKeySEC1(key.w.affineX, key.w.affineY)

    fun publicKeySEC1(x: BigInteger, y: BigInteger): ByteArray {
        require(x.signum() >= 0 && y.signum() >= 0)
        return ByteArray(65).also { output ->
            output[0] = 0x04
            fixedCoordinate(x).copyInto(output, 1)
            fixedCoordinate(y).copyInto(output, 33)
        }
    }

    fun thumbprint(publicKeySEC1: ByteArray): ByteArray {
        require(publicKeySEC1.size == 65 && publicKeySEC1[0] == 0x04.toByte())
        return MessageDigest.getInstance("SHA-256").digest(publicKeySEC1)
    }

    /** Canonical SC-DEVICE-PROOF-v1 bytes signed by the Android Keystore key. */
    fun proofMessage(challenge: CommercialDeviceChallenge, publicKeySEC1: ByteArray): ByteArray {
        require(publicKeySEC1.size == 65 && publicKeySEC1[0] == 0x04.toByte())
        val audience = challenge.audience.toByteArray(StandardCharsets.UTF_8)
        val challengeId = challenge.challengeId.toByteArray(StandardCharsets.UTF_8)
        require(audience.size in 1..128 && challengeId.size in 1..128)
        val prefix = "SC-DEVICE-PROOF-v1".toByteArray(StandardCharsets.UTF_8)
        val result = ByteBuffer.allocate(
            prefix.size + 1 + 1 + 2 + audience.size + 2 + challengeId.size +
                32 + Long.SIZE_BYTES + publicKeySEC1.size,
        ).order(ByteOrder.BIG_ENDIAN)
        result.put(prefix)
            .put(0)
            .put(challenge.operation.proofValue.toByte())
            .putShort(audience.size.toShort()).put(audience)
            .putShort(challengeId.size.toShort()).put(challengeId)
            .put(challenge.nonce)
            .putLong(challenge.expiresAtUnixSeconds)
            .put(publicKeySEC1)
        audience.fill(0)
        challengeId.fill(0)
        return result.array()
    }

    private fun fixedCoordinate(value: BigInteger): ByteArray {
        val raw = value.toByteArray()
        require(raw.size <= 33)
        val start = if (raw.size == 33 && raw[0] == 0.toByte()) 1 else 0
        require(raw.size - start <= 32)
        return ByteArray(32).also { raw.copyInto(it, 32 - (raw.size - start), start) }
    }
}
