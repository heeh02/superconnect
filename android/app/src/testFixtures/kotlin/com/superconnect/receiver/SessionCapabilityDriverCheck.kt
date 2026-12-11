package com.superconnect.receiver

import org.json.JSONObject

private const val RECEIVER_BIT = 1L shl 1
private const val EXTEND_BIT = 1L shl 8
private const val MIRROR_BIT = 1L shl 9
private const val PRIMARY_BIT = 1L shl 10
private const val TCP_BIT = 1L shl 16
private const val HOST_BIT = 1L shl 0
private const val SINK_WINDOWED = 1L shl 16
private const val INPUT_REMOTE_CONTROL = 1L shl 25
private const val TRANSPORT_RELIABLE = 1L shl 32
private const val TOPOLOGY_DIRECT = 1L shl 40

private fun product(role: Long, source: Long) = ProductCapabilityProfileV2.create(
    localRoleBits = role,
    sourceTopologyBits = source,
    sinkPresentationBits = SINK_WINDOWED,
    inputPolicyBits = INPUT_REMOTE_CONTROL,
    transportPreferenceBits = TRANSPORT_RELIABLE,
    topologyBits = TOPOLOGY_DIRECT,
) ?: error("invalid fixture product profile")

private val receiverStandard = product(IntentV2Bits.ROLE_SINK,
    IntentV2Bits.SOURCE_EXTEND or IntentV2Bits.SOURCE_MIRROR or IntentV2Bits.SOURCE_PRIMARY)
private val receiverFree = product(IntentV2Bits.ROLE_SINK, IntentV2Bits.SOURCE_EXTEND)
private val sourceStandard = product(IntentV2Bits.ROLE_SOURCE,
    IntentV2Bits.SOURCE_EXTEND or IntentV2Bits.SOURCE_MIRROR or IntentV2Bits.SOURCE_PRIMARY)

private fun legacyEnvelope(
    kind: String,
    generation: String,
    projection: String,
    capabilities: String,
) = JSONObject().put("type", "capability").put("capabilityEnvelope", JSONObject()
    .put("kind", kind).put("generation", generation).put("version", 1)
    .put("capabilities", capabilities).put("offererRole", "host")
    .put("selectorRole", "receiver").put("projection", projection).put("transport", "tcp"))
    .toString().toByteArray(Charsets.UTF_8)

private fun profile(
    generation: Long = 91,
    senderRole: IntentV2Role = IntentV2Role.Source,
    value: ProductCapabilityProfileV2 = sourceStandard,
): ByteArray = CapabilityIntentV2Native.encodeProfileWire(
    CapabilityIntentProfileV2ProductAdvertisement(generation, 2, senderRole, value),
) ?: error("fixture profile did not encode")

private fun resolved(
    role: IntentV2Role,
    source: IntentV2SourceTopology = IntentV2SourceTopology.Mirror,
    input: IntentV2InputPolicy = IntentV2InputPolicy.RemoteControl,
) = IntentV2Resolved(
    role,
    source,
    IntentV2SinkPresentation.Windowed,
    input,
    IntentV2Transport.Reliable,
    IntentV2Topology.Direct,
)

private fun transaction(
    kind: CapabilityIntentV2WireKind,
    generation: Long = 91,
    offerer: IntentV2Role = IntentV2Role.Source,
    selector: IntentV2Role = IntentV2Role.Sink,
    value: IntentV2Resolved = resolved(
        if (kind == CapabilityIntentV2WireKind.Offer) offerer else selector,
    ),
    projection: IntentV2SourceTopology = value.sourceTopology,
): ByteArray = CapabilityIntentV2Native.encodeWire(CapabilityIntentV2WireMessage(
    kind = kind,
    generation = generation,
    negotiationVersion = 2,
    offererRole = offerer,
    selectorRole = selector,
    projection = projection,
    transport = value.transport,
    resolved = value,
)) ?: error("fixture transaction did not encode")

private fun ByteArray.replacing(old: String, new: String): ByteArray =
    toString(Charsets.UTF_8).replace(old, new).toByteArray(Charsets.UTF_8)

private class Harness(
    productProfile: ProductCapabilityProfileV2 = receiverStandard,
    val sent: MutableList<ByteArray> = mutableListOf(),
    val completed: MutableList<Pair<Long, Boolean>> = mutableListOf(),
    val logs: MutableList<String> = mutableListOf(),
) {
    var fatal = 0
    val driver = SessionCapabilityDriver(
        legacyGeneration = 10,
        authorizedCapabilities = RECEIVER_BIT or EXTEND_BIT or MIRROR_BIT or PRIMARY_BIT or TCP_BIT,
        productProfileV2 = productProfile,
        sendControl = sent::add,
        complete = { operation, success -> completed += operation to success },
        fatal = { fatal += 1 },
        log = logs::add,
    )

    fun beginV2(operation: Long = 90) {
        check(driver.observeHello(typedHello(2)))
        driver.begin(operation)
    }

    fun exchangeProfiles(generation: Long = 91) {
        driver.receiveIntentProfile(profile(generation))
    }
}

private fun typedHello(intentVersion: Int?): SessionHelloMessage = SessionHelloMessage(
    kind = SessionHelloWireNative.KIND_HELLO,
    legacyRole = "mac",
    capabilityVersion = 1,
    capabilityIntentVersion = intentVersion,
    peerId = "source",
)

private fun freeAndStandardProfilesStayPhysical() {
    Harness(productProfile = receiverFree).run {
        beginV2(95); exchangeProfiles()
        val local = CapabilityIntentV2Native.decodeProfileWire(sent.single())
            ?: error("Free profile did not encode")
        check(local.peerProfile.capabilityBits and IntentV2Bits.SOURCE_EXTEND != 0L)
        check(local.peerProfile.capabilityBits and IntentV2Bits.SOURCE_MIRROR == 0L)
        driver.receiveIntent(transaction(
            CapabilityIntentV2WireKind.Offer,
            value = resolved(IntentV2Role.Source, IntentV2SourceTopology.Extend),
        ))
        driver.receiveIntent(transaction(
            CapabilityIntentV2WireKind.Commit,
            value = resolved(IntentV2Role.Sink, IntentV2SourceTopology.Extend),
        ))
        check(completed == listOf(95L to true))
        driver.close()
    }
    Harness(productProfile = receiverFree).run {
        beginV2(96); exchangeProfiles()
        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer))
        check(completed == listOf(96L to false))
        driver.close()
    }
}

private fun completesGeneration91V2() {
    Harness().run {
        beginV2()
        check(sent.isEmpty() && completed.isEmpty())
        exchangeProfiles()
        check(sent.size == 1)
        val local = CapabilityIntentV2Native.decodeProfileWire(sent.single())
            ?: error("local Product advertisement did not decode as a Peer fact")
        check(local.generation == 91L && local.senderRole == IntentV2Role.Sink)
        check(local.peerProfile.capabilityBits == receiverStandard.axes.capabilityBits)

        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer))
        check(sent.size == 2)
        val selection = CapabilityIntentV2Native.decodeWire(sent.last())
            ?: error("selection did not use the strict transaction codec")
        check(selection.kind == CapabilityIntentV2WireKind.Selection)
        check(selection.generation == 91L)
        check(selection.resolved == resolved(IntentV2Role.Sink))
        check(completed.isEmpty())

        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Commit))
        check(completed == listOf(90L to true) && fatal == 0)
        check(logs.any { it.contains("intent v2 binding committed") })
        driver.close()
    }
}

private fun staleDuplicateMalformedMixedAndAxesFailClosed() {
    Harness().run {
        beginV2(101); exchangeProfiles()
        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer, generation = 90))
        check(completed == listOf(101L to false))
        driver.close()
    }
    Harness().run {
        beginV2(102); exchangeProfiles(); driver.receiveIntentProfile(profile())
        check(completed == listOf(102L to false))
        driver.close()
    }
    Harness().run {
        beginV2(103); exchangeProfiles()
        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer))
        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer))
        check(completed == listOf(103L to false))
        driver.close()
    }
    Harness().run {
        beginV2(104)
        val duplicate = profile().replacing(
            "\"generation\":\"91\"",
            "\"generation\":\"91\",\"generation\":\"91\"",
        )
        driver.receiveIntentProfile(duplicate)
        check(completed == listOf(104L to false))
        driver.close()
    }
    Harness().run {
        beginV2(105); exchangeProfiles()
        driver.receiveControl(legacyEnvelope("offer", "91", "mirror", "1"))
        check(completed == listOf(105L to false))
        driver.close()
    }
    Harness().run {
        beginV2(106); exchangeProfiles()
        val invalidRoles = transaction(
            CapabilityIntentV2WireKind.Offer,
            selector = IntentV2Role.Relay,
        )
        driver.receiveIntent(invalidRoles)
        check(completed == listOf(106L to false))
        driver.close()
    }
    Harness().run {
        beginV2(107)
        val extendOnlyPeer = product(IntentV2Bits.ROLE_SOURCE, IntentV2Bits.SOURCE_EXTEND)
        driver.receiveIntentProfile(profile(value = extendOnlyPeer))
        driver.receiveIntent(transaction(CapabilityIntentV2WireKind.Offer))
        check(completed == listOf(107L to false))
        driver.close()
    }
    Harness().run {
        beginV2(108); exchangeProfiles()
        val malformedAxes = transaction(
            CapabilityIntentV2WireKind.Offer,
            value = resolved(IntentV2Role.Source),
        ).replacing("\"projection\":\"mirror\"", "\"projection\":\"extend\"")
        driver.receiveIntent(malformedAxes)
        check(completed == listOf(108L to false))
        driver.close()
    }
}

private fun legacyFallbackIsUnchanged() {
    for (intentVersion in listOf<Int?>(null, 1, 3)) {
        val completed = mutableListOf<Pair<Long, Boolean>>()
        val driver = SessionCapabilityDriver(
            legacyGeneration = 11,
            authorizedCapabilities = CapabilityNegotiation.BASELINE_RECEIVER_CAPABILITIES,
            productProfileV2 = receiverStandard,
            sendControl = {},
            complete = { operation, success -> completed += operation to success },
            fatal = {},
            log = {},
        )
        check(driver.observeHello(typedHello(intentVersion)))
        driver.begin(200 + (intentVersion ?: 0).toLong())
        driver.receiveControl(legacyEnvelope(
            "offer", "11", "extend",
            java.lang.Long.toUnsignedString(HOST_BIT or EXTEND_BIT or TCP_BIT),
        ))
        driver.receiveControl(legacyEnvelope("commit", "11", "extend", "0"))
        check(completed.single().second)
        driver.close()
    }

    Harness().run {
        check(driver.observeHello(typedHello(null)))
        driver.begin(210)
        driver.receiveIntentProfile(profile(10))
        check(completed == listOf(210L to false))
        driver.close()
    }
}

fun main() {
    completesGeneration91V2()
    freeAndStandardProfilesStayPhysical()
    staleDuplicateMalformedMixedAndAxesFailClosed()
    legacyFallbackIsUnchanged()
    println("android_session_capability_driver_v2_active_ok")
}
