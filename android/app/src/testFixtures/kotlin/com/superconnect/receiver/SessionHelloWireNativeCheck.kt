package com.superconnect.receiver

fun main() {
    val hello = SessionHelloMessage(
        kind = SessionHelloWireNative.KIND_HELLO,
        legacyRole = "mac",
        authVersion = 1,
        recordVersion = 1,
        capabilityVersion = 1,
        capabilityIntentVersion = 2,
        frameMetaVersion = 2,
        udpVideoVersion = 2,
        peerId = "sender-1",
        platform = "android",
        deviceName = "工作室 Android",
        pairingToken = "ble-nearby-token",
        supportedRoles = setOf("host"),
        desiredRole = "host",
        projectionMode = "extend",
        caps = SessionHelloCaps(maxWidth = 3_840, maxHeight = 2_160, hidpi = true),
        enrollmentKey = ByteArray(65) { 7 },
    )
    val wire = checkNotNull(SessionHelloWireNative.encode(hello))
    val decodedHello = checkNotNull(SessionHelloWireNative.decode(wire))
    check(decodedHello.enrollmentKey!!.contentEquals(hello.enrollmentKey!!))
    check(decodedHello.copy(enrollmentKey = hello.enrollmentKey) == hello)
    check(decodedHello.capabilityVersion == 1 && decodedHello.capabilityIntentVersion == 2)

    val ack = SessionHelloMessage(
        kind = SessionHelloWireNative.KIND_HELLO_ACK,
        legacyRole = "pad",
        authVersion = 1,
        recordVersion = 1,
        capabilityVersion = 1,
        capabilityIntentVersion = 2,
        frameMetaVersion = 2,
        mediaRecoveryVersion = 1,
        udpVideoVersion = 2,
        udpVideoPort = 8_890,
        peerId = "sink-1",
        platform = "android",
        supportedRoles = setOf("receiver"),
        acceptedRole = "receiver",
        caps = SessionHelloCaps(
            codecs = 3, screenWidth = 2_560, screenHeight = 1_600,
            scale = 2.0, refreshRate = 120, pen = true,
        ),
        enrollmentKey = ByteArray(65) { 9 },
        challenge = ByteArray(32) { 8 },
        needsPairing = true,
    )
    val ackWire = checkNotNull(SessionHelloWireNative.encode(ack))
    val decodedAck = checkNotNull(SessionHelloWireNative.decode(ackWire))
    check(decodedAck.enrollmentKey!!.contentEquals(ack.enrollmentKey!!))
    check(decodedAck.challenge!!.contentEquals(ack.challenge!!))
    check(decodedAck.copy(enrollmentKey = ack.enrollmentKey, challenge = ack.challenge) == ack)
    check(SessionHelloWireNative.decode("{}".toByteArray()) == null)
    decodedHello.zeroizeSensitive()
    decodedAck.zeroizeSensitive()
    check(checkNotNull(decodedHello.enrollmentKey).all { it == 0.toByte() } &&
        checkNotNull(decodedAck.enrollmentKey).all { it == 0.toByte() } &&
        checkNotNull(decodedAck.challenge).all { it == 0.toByte() })
    hello.zeroizeSensitive(); ack.zeroizeSensitive(); wire.fill(0); ackWire.fill(0)
    println("android_session_hello_wire_ok")
}
