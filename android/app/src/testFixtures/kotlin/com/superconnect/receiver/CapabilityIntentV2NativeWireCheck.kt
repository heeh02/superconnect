package com.superconnect.receiver

private val sourceProfile = checkNotNull(ProductCapabilityProfileV2.create(
    IntentV2Bits.ROLE_SOURCE,
    IntentV2Bits.SOURCE_MIRROR,
    IntentV2Bits.SINK_WINDOWED,
    IntentV2Bits.INPUT_VIEW_ONLY,
    IntentV2Bits.TRANSPORT_RELIABLE,
    IntentV2Bits.TOPOLOGY_DIRECT,
))

private fun intent(kind: CapabilityIntentV2WireKind, generation: Long = -1L) =
    CapabilityIntentV2WireMessage(
        kind = kind,
        generation = generation,
        negotiationVersion = 2,
        offererRole = IntentV2Role.Source,
        selectorRole = IntentV2Role.Sink,
        projection = IntentV2SourceTopology.Mirror,
        transport = IntentV2Transport.Reliable,
        resolved = IntentV2Resolved(
            if (kind == CapabilityIntentV2WireKind.Offer) IntentV2Role.Source
            else IntentV2Role.Sink,
            IntentV2SourceTopology.Mirror,
            IntentV2SinkPresentation.Windowed,
            IntentV2InputPolicy.ViewOnly,
            IntentV2Transport.Reliable,
            IntentV2Topology.Direct,
        ),
    )

private fun canonicalWireRoundTripsThroughRust() {
    for (kind in CapabilityIntentV2WireKind.entries) {
        val expected = intent(kind)
        val encoded = checkNotNull(CapabilityIntentV2Native.encodeWire(expected))
        check(encoded.toString(Charsets.UTF_8)
            .contains("\"generation\":\"18446744073709551615\""))
        check(CapabilityIntentV2Native.decodeWire(encoded) == expected)
    }
    check(CapabilityIntentV2Native.encodeWire(intent(
        CapabilityIntentV2WireKind.Offer, generation = 0,
    )) == null)
    check(CapabilityIntentV2Native.decodeWire(
        "{\"type\":\"capability_intent_v2\"}".toByteArray(),
    ) == null)
    check(CapabilityIntentV2Native.decodeWire(ByteArray(1_025) { ' '.code.toByte() }) == null)
}

private fun canonicalProfileRoundTripsThroughRust() {
    val expected = CapabilityIntentProfileV2ProductAdvertisement(
        generation = -1L,
        schemaVersion = 2,
        senderRole = IntentV2Role.Source,
        productProfile = sourceProfile,
    )
    val encoded = checkNotNull(CapabilityIntentV2Native.encodeProfileWire(expected))
    check(encoded.toString(Charsets.UTF_8)
        .contains("\"generation\":\"18446744073709551615\""))
    val decoded = checkNotNull(CapabilityIntentV2Native.decodeProfileWire(encoded))
    check(decoded.generation == -1L)
    check(decoded.senderRole == IntentV2Role.Source)
    check(decoded.peerProfile.capabilityBits == sourceProfile.axes.capabilityBits)
    check(CapabilityIntentV2Native.encodeProfileWire(expected.copy(generation = 0)) == null)
    check(CapabilityIntentV2Native.encodeProfileWire(
        expected.copy(senderRole = IntentV2Role.Sink),
    ) == null)
    check(CapabilityIntentProfileV2AxisContract.project(
        sourceProfile.axes.capabilityBits or Long.MIN_VALUE,
    ) == null)
    check(ProductCapabilityProfileV2.create(
        IntentV2Bits.ROLE_SOURCE, IntentV2Bits.SOURCE_MIRROR, 0,
        IntentV2Bits.INPUT_VIEW_ONLY, IntentV2Bits.TRANSPORT_RELIABLE,
        IntentV2Bits.TOPOLOGY_DIRECT,
    ) == null)
    check(CapabilityIntentV2Native.decodeProfileWire(ByteArray(769) { ' '.code.toByte() }) == null)
}

fun main() {
    canonicalWireRoundTripsThroughRust()
    canonicalProfileRoundTripsThroughRust()
    println("android_capability_intent_v2_native_wire_ok")
}
