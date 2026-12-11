package com.superconnect.receiver

private const val RECEIVER = 1L shl 1
private const val EXTEND = 1L shl 8
private const val MIRROR = 1L shl 9
private const val TCP = 1L shl 16
private const val HOST = 1L shl 0

fun main() {
    val wireMessage = CapabilityMessage(
        CapabilityMessageKind.Offer, -1, 1, HOST or MIRROR or TCP,
        CapabilityNegotiation.ROLE_HOST, CapabilityNegotiation.ROLE_RECEIVER,
        CapabilityProjection.Mirror,
    )
    val wire = checkNotNull(CapabilityNative.encodeWire(wireMessage))
    check(String(wire, Charsets.UTF_8) ==
        "{\"type\":\"capability\",\"capabilityEnvelope\":{\"kind\":\"offer\"," +
        "\"generation\":\"18446744073709551615\",\"version\":1," +
        "\"capabilities\":\"66049\",\"offererRole\":\"host\"," +
        "\"selectorRole\":\"receiver\",\"projection\":\"mirror\",\"transport\":\"tcp\"}}")
    check(CapabilityNative.decodeWire(wire) == wireMessage)
    check(CapabilityNative.decodeWire(wire + byteArrayOf(0)) == null)
    CapabilityNegotiation(7, RECEIVER or EXTEND or TCP, CapabilityProjection.Extend).use { legacy ->
        val effects = legacy.peerHello(null)
        check(effects.size == 2)
        val binding = (effects.last() as CapabilityEffect.Connected).binding
        check(!binding.negotiated && binding.projection == CapabilityProjection.Extend)
    }
    CapabilityNegotiation(8, RECEIVER or MIRROR or TCP, CapabilityProjection.Mirror).use { selector ->
        check(selector.peerHello(1).isEmpty())
        val selection = selector.message(CapabilityMessage(
            CapabilityMessageKind.Offer, 8, 1, HOST or MIRROR or TCP,
            CapabilityNegotiation.ROLE_HOST, CapabilityNegotiation.ROLE_RECEIVER,
            CapabilityProjection.Mirror,
        ))
        check(selection.single() is CapabilityEffect.Send)
        val complete = selector.message(CapabilityMessage(
            CapabilityMessageKind.Commit, 8, 1, 0,
            CapabilityNegotiation.ROLE_HOST, CapabilityNegotiation.ROLE_RECEIVER,
            CapabilityProjection.Mirror,
        ))
        check(complete.size == 2)
        check((complete.last() as CapabilityEffect.Connected).binding.negotiated)
    }
    println("android_capability_active_ok")
}
