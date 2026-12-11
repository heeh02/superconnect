package com.superconnect.receiver

/** Emits no peer identity, address, key, payload, or exception message. */
internal fun standardSourceNativeMarkerReady(read: () -> Int, log: (String) -> Unit): Boolean {
    val marker = runCatching(read).getOrElse { error ->
        log("source handshake stage=native_marker outcome=failed class=${error.javaClass.simpleName}")
        return false
    }
    log("source handshake stage=native_marker outcome=${if (marker == 1) "completed" else "failed"}")
    return marker == 1
}

/** The adapter's synchronous write returns only after the whole HELLO frame was flushed. */
internal fun standardSourceWriteHello(
    localPeerId: String,
    deviceName: String,
    authVersion: Int,
    publicKey: ByteArray,
    send: (ByteArray) -> Boolean,
    log: (String) -> Unit,
): Boolean {
    val hello = SessionHelloMessage(
        kind = SessionHelloWireNative.KIND_HELLO,
        legacyRole = "mac",
        authVersion = authVersion,
        recordVersion = 1,
        capabilityVersion = 1,
        capabilityIntentVersion = 2,
        frameMetaVersion = StandardSourceMediaContract.REQUIRED_VERSION,
        mediaRecoveryVersion = 1,
        peerId = localPeerId,
        platform = "android",
        deviceName = deviceName,
        supportedRoles = setOf("host"),
        desiredRole = "host",
        projectionMode = "mirror",
        caps = SessionHelloCaps(maxWidth = 3_840, maxHeight = 2_160, hidpi = true),
        enrollmentKey = publicKey,
    )
    val payload = runCatching { SessionHelloWireNative.encode(hello) }.getOrElse { error ->
        log("source handshake stage=hello_encode outcome=failed class=${error.javaClass.simpleName}")
        return false
    }
    if (payload == null) {
        log("source handshake stage=hello_encode outcome=failed")
        return false
    }
    log("source handshake stage=hello_encode outcome=completed")
    val sent = try {
        runCatching { send(payload) }.getOrElse { error ->
            log("source handshake stage=hello_write outcome=failed class=${error.javaClass.simpleName}")
            return false
        }
    } finally {
        payload.fill(0)
    }
    log("source handshake stage=hello_write outcome=${if (sent) "completed" else "failed"}")
    return sent
}
