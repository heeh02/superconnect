package com.superconnect.receiver

internal object AuthWireNativeCheck {
    fun run() {
        val auth = AuthWireMessage.Auth(ByteArray(32), ByteArray(32) { 1 })
        val wire = AuthWireNative.encode(auth) ?: error("auth encode failed")
        check(String(wire, Charsets.UTF_8) ==
            "{\"type\":\"auth\",\"proof\":\"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=\",\"macNonce\":\"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE=\"}")
        val decoded = AuthWireNative.decode(wire) as? AuthWireMessage.Auth
            ?: error("auth decode failed")
        check(decoded.proof.contentEquals(ByteArray(32)))
        check(decoded.challenge.contentEquals(ByteArray(32) { 1 }))

        val pair = AuthWireMessage.PairSecret(ByteArray(48) { 2 }, ByteArray(16) { 3 }, ByteArray(12) { 4 })
        val pairWire = AuthWireNative.encode(pair) ?: error("pair encode failed")
        val pairDecoded = AuthWireNative.decode(pairWire) as? AuthWireMessage.PairSecret
            ?: error("pair decode failed")
        check(pairDecoded.sealedSecret.contentEquals(pair.sealedSecret))
        check(pairDecoded.pairingSalt.contentEquals(pair.pairingSalt))
        check(pairDecoded.aeadNonce.contentEquals(pair.aeadNonce))
        check(AuthWireNative.decode("{\"type\":\"auth_ack\",\"proof\":\"bad\"}".toByteArray()) == null)
    }
}
