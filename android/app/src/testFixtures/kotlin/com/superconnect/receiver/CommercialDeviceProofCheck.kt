package com.superconnect.receiver

import java.math.BigInteger
import java.security.MessageDigest

fun main() {
    val x = BigInteger("01".repeat(32), 16)
    val y = BigInteger("02".repeat(32), 16)
    val publicKey = CommercialDeviceKeyMaterial.publicKeySEC1(x, y)
    check(publicKey.size == 65 && publicKey[0] == 0x04.toByte())
    check(publicKey.copyOfRange(1, 33).all { it == 1.toByte() })
    check(publicKey.copyOfRange(33, 65).all { it == 2.toByte() })
    val expectedThumbprint = MessageDigest.getInstance("SHA-256").digest(publicKey)
    check(CommercialDeviceKeyMaterial.thumbprint(publicKey).contentEquals(expectedThumbprint))

    val challenge = CommercialDeviceChallenge(
        operation = CommercialDeviceOperation.ENROLL,
        audience = "com.superconnect.receiver",
        challengeId = "challenge-1",
        nonce = ByteArray(32) { (it + 1).toByte() },
        expiresAtUnixSeconds = 2_000_000_300,
        serverTimeUnixSeconds = 2_000_000_010,
    )
    val message = CommercialDeviceKeyMaterial.proofMessage(challenge, publicKey)
    check(message.copyOfRange(0, 18).contentEquals("SC-DEVICE-PROOF-v1".toByteArray()))
    check(message[18] == 0.toByte() && message[19] == 1.toByte())
    check(message.takeLast(65).toByteArray().contentEquals(publicKey))
    publicKey.fill(0)
    message.fill(0)
    expectedThumbprint.fill(0)
    println("android commercial device proof encoding ok")
}
