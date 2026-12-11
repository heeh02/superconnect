package com.superconnect.receiver

import org.json.JSONObject

private fun failClosedSourceProfile() = ProductCapabilityProfileV2.create(
    localRoleBits = IntentV2Bits.ROLE_SOURCE,
    sourceTopologyBits = IntentV2Bits.SOURCE_MIRROR,
    sinkPresentationBits = IntentV2Bits.SINK_WINDOWED,
    inputPolicyBits = IntentV2Bits.INPUT_VIEW_ONLY,
    transportPreferenceBits = IntentV2Bits.TRANSPORT_RELIABLE,
    topologyBits = IntentV2Bits.TOPOLOGY_DIRECT,
) ?: error("invalid fail-closed source profile")

private fun failClosedSinkProfile() = ProductCapabilityProfileV2.create(
    localRoleBits = IntentV2Bits.ROLE_SINK,
    sourceTopologyBits = IntentV2Bits.SOURCE_MIRROR,
    sinkPresentationBits = IntentV2Bits.SINK_WINDOWED,
    inputPolicyBits = IntentV2Bits.INPUT_VIEW_ONLY,
    transportPreferenceBits = IntentV2Bits.TRANSPORT_RELIABLE,
    topologyBits = IntentV2Bits.TOPOLOGY_DIRECT,
) ?: error("invalid fail-closed sink profile")

private fun selection(generation: Long): ByteArray = CapabilityIntentV2Native.encodeWire(
    CapabilityIntentV2WireMessage(
        kind = CapabilityIntentV2WireKind.Selection,
        generation = generation,
        negotiationVersion = 2,
        offererRole = IntentV2Role.Source,
        selectorRole = IntentV2Role.Sink,
        projection = IntentV2SourceTopology.Mirror,
        transport = IntentV2Transport.Reliable,
        resolved = IntentV2Resolved(
            localRole = IntentV2Role.Sink,
            sourceTopology = IntentV2SourceTopology.Mirror,
            sinkPresentation = IntentV2SinkPresentation.Windowed,
            inputPolicy = IntentV2InputPolicy.ViewOnly,
            transport = IntentV2Transport.Reliable,
            topology = IntentV2Topology.Direct,
        ),
    ),
) ?: error("selection did not encode")

private class SourceCapabilityHarness(
    private val generation: Long,
    reducerFactory: (CapabilityIntentV2Config) -> CapabilityIntentV2Reducer =
        ::CapabilityIntentV2Reducer,
) {
    val sent = mutableListOf<ByteArray>()
    val completions = mutableListOf<Pair<Long, Boolean>>()
    var failed = false
    var readyObserved = false
    val driver = StandardSourceCapabilityDriver(
        generation = generation,
        sourceProfile = failClosedSourceProfile(),
        sendControl = { sent += it; true },
        fatal = { _, _ -> failed = true },
        reducerFactory = reducerFactory,
    )

    fun hello() {
        check(driver.observeHelloAck(SessionHelloMessage(
            kind = SessionHelloWireNative.KIND_HELLO_ACK,
            legacyRole = "pad",
            capabilityIntentVersion = 2,
            peerId = "sink",
        )))
    }

    fun profile() {
        driver.receiveProfile(CapabilityIntentV2Native.encodeProfileWire(
            CapabilityIntentProfileV2ProductAdvertisement(
                generation = generation,
                schemaVersion = 2,
                senderRole = IntentV2Role.Sink,
                productProfile = failClosedSinkProfile(),
            ),
        ) ?: error("sink profile did not encode"))
    }

    fun begin() {
        driver.begin(77) { operation, success ->
            completions += operation to success
            if (success) readyObserved = true
        }
    }
}

private fun duplicatedOutOfOrderSelectionNeverReachesReady() {
    SourceCapabilityHarness(41).run {
        hello()
        val duplicated = selection(41)
        driver.receiveIntent(duplicated)
        driver.receiveIntent(duplicated)
        check(failed)
        check(completions.isEmpty())
        check(!readyObserved)
        driver.close()
    }
}

private fun duplicateAfterCommitCannotRemainReady() {
    SourceCapabilityHarness(42).run {
        hello(); profile(); begin()
        val duplicated = selection(42)
        driver.receiveIntent(duplicated)
        check(completions == listOf(77L to true))
        driver.receiveIntent(duplicated)
        check(failed) { "post-commit duplicate selection did not fail the transport owner" }
        driver.close()
    }
}

private fun capabilityProfileWaitsForRecordBackedBegin() {
    SourceCapabilityHarness(43).run {
        hello()
        check(sent.isEmpty()) {
            "source capability profile escaped before Core released CommitCapabilities"
        }
        profile()
        check(sent.isEmpty()) {
            "peer profile caused a pre-Record source capability response"
        }
        begin()
        check(sent.isNotEmpty() && CapabilityIntentV2Native.decodeProfileWire(sent.first()) != null) {
            "record-backed begin did not publish the source capability profile first"
        }
        driver.close()
    }
}

private fun nativeReducerFreeFailuresRetainTheExactHandleForRetry() {
    var sessionFrees = 0
    val session = SessionReducer(
        "retryable-session".toByteArray(),
        trustedLocal = false,
        side = SessionReducerSide.Initiator,
        mediaRole = SessionReducerMediaRole.Host,
        freeHandle = { handle ->
            sessionFrees += 1
            if (sessionFrees == 1) error("synthetic session free failure")
            SessionNative.nativeFree(handle)
        },
    )
    check(runCatching(session::close).isFailure)
    check(session.snapshot().generation == session.generation) {
        "failed Session native free discarded its exact handle"
    }
    session.close()
    check(sessionFrees == 2 && runCatching(session::snapshot).isFailure)

    var intentFrees = 0
    val intent = CapabilityIntentV2Reducer(CapabilityIntentV2Config(
        generation = 501,
        productCapabilities = failClosedSourceProfile().axes.capabilityBits,
        peerCapabilities = failClosedSinkProfile().axes.capabilityBits,
        side = 1,
        desiredPeerRole = IntentV2Role.Sink,
        resolved = IntentV2Resolved(IntentV2Role.Source, IntentV2SourceTopology.Mirror,
            IntentV2SinkPresentation.Windowed, IntentV2InputPolicy.ViewOnly,
            IntentV2Transport.Reliable, IntentV2Topology.Direct),
    ), freeHandle = { handle ->
        intentFrees += 1
        if (intentFrees == 1) error("synthetic intent free failure")
        CapabilityIntentV2Native.nativeFree(handle)
    })
    check(runCatching(intent::close).isFailure)
    check(intent.snapshot().generation == 501L) {
        "failed capability-intent native free discarded its exact handle"
    }
    intent.close()
    check(intentFrees == 2 && runCatching(intent::snapshot).isFailure)
}

private fun capabilityDriverRetainsFailedReducerCloseForSessionRetry() {
    var frees = 0
    lateinit var reducer: CapabilityIntentV2Reducer
    val harness = SourceCapabilityHarness(502, reducerFactory = { config ->
        CapabilityIntentV2Reducer(config, freeHandle = { handle ->
            frees += 1
            if (frees == 1) error("synthetic capability driver free failure")
            CapabilityIntentV2Native.nativeFree(handle)
        }).also { reducer = it }
    })
    harness.hello(); harness.profile(); harness.begin()
    check(runCatching(harness.driver::close).isFailure)
    check(reducer.snapshot().generation == 502L) {
        "capability driver forgot the reducer whose close failed"
    }
    harness.driver.close()
    check(frees == 2 && runCatching(reducer::snapshot).isFailure)
}

fun main() {
    nativeReducerFreeFailuresRetainTheExactHandleForRetry()
    capabilityDriverRetainsFailedReducerCloseForSessionRetry()
    duplicatedOutOfOrderSelectionNeverReachesReady()
    duplicateAfterCommitCannotRemainReady()
    capabilityProfileWaitsForRecordBackedBegin()
    println("ok: duplicate/out-of-order selection fails closed and cannot remain Ready")
    println("ok: duplicated pre-transaction selection never reaches Ready")
}
