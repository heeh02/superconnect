package com.superconnect.receiver


/** Standard source-side offerer. Missing v2, legacy envelopes, or axis mismatch are terminal. */
internal class StandardSourceCapabilityDriver(
    private val generation: Long,
    private val sourceProfile: ProductCapabilityProfileV2,
    private val sendControl: (ByteArray) -> Boolean,
    private val fatal: (String, StandardSourceSessionFailure) -> Unit,
    private val log: (String) -> Unit = {},
    private val reducerFactory: (CapabilityIntentV2Config) -> CapabilityIntentV2Reducer =
        ::CapabilityIntentV2Reducer,
) : AutoCloseable {
    private val localIntent = sourceProfile.sourceIntent()
    private var helloObserved = false
    private var localProfileSent = false
    private var peerProfile: CapabilityIntentProfileV2PeerAdvertisement? = null
    private var reducer: CapabilityIntentV2Reducer? = null
    private var operation = 0L
    private var complete: ((Long, Boolean) -> Unit)? = null
    private var committed = false
    private var selectionObserved = false
    private var closed = false

    fun observeHelloAck(value: SessionHelloMessage): Boolean {
        if (helloObserved || closed || value.capabilityIntentVersion != VERSION) {
            fail("capability-intent v2 required")
            return false
        }
        helloObserved = true
        return !closed
    }

    fun begin(operation: Long, complete: (Long, Boolean) -> Unit) {
        if (!helloObserved || operation == 0L || this.operation != 0L || closed) {
            fail("invalid capability commit operation")
            return
        }
        this.operation = operation
        this.complete = complete
        // Core emits CommitCapabilities only after the matching Record activation completion.
        // Keep every capability/profile byte behind that portable state boundary.
        publishLocalProfile()
        maybeStart()
    }

    fun receiveProfile(source: ByteArray) {
        if (!helloObserved || peerProfile != null || reducer != null || closed) {
            fail("unexpected capability profile")
            return
        }
        val profile = CapabilityIntentV2Native.decodeProfileWire(source)
        if (profile == null || profile.senderRole != IntentV2Role.Sink ||
            profile.generation != generation) {
            fail("invalid sink capability profile")
            return
        }
        peerProfile = profile
        maybeStart()
    }

    fun receiveIntent(source: ByteArray) {
        val active = reducer ?: return fail("intent message before profile exchange")
        if (selectionObserved) return fail("duplicate capability selection")
        val message = CapabilityIntentV2Native.decodeWire(source)
        if (message == null || message.generation != generation ||
            message.kind != CapabilityIntentV2WireKind.Selection) {
            fail("invalid capability selection")
            return
        }
        selectionObserved = true
        val effects = active.apply(CapabilityIntentV2Event(
            type = EVENT_SELECTION,
            generation = generation,
            version = message.negotiationVersion,
            hasVersion = true,
            offererRole = message.offererRole,
            selectorRole = message.selectorRole,
            projection = message.projection,
            transport = message.transport,
            resolved = message.resolved,
        ))
        if (effects.isEmpty()) return fail("capability selection produced no transition")
        execute(effects)
    }

    fun receiveLegacyOrMalformed() = fail("legacy or malformed capability control")

    /** The exact Rust-committed source intent; unavailable before commit or after teardown. */
    fun resolvedIntent(): IntentV2Resolved? = localIntent.takeIf { committed && !closed }

    private fun publishLocalProfile() {
        if (localProfileSent || closed) return fail("duplicate source capability profile")
        val encoded = CapabilityIntentV2Native.encodeProfileWire(
            CapabilityIntentProfileV2ProductAdvertisement(
                generation = generation,
                schemaVersion = VERSION,
                senderRole = IntentV2Role.Source,
                productProfile = sourceProfile,
            ),
        ) ?: return fail("source profile encode failed")
        if (!sendControl(encoded)) return fail("source profile send failed",
            StandardSourceSessionFailure.Network)
        localProfileSent = true
    }

    private fun maybeStart() {
        if (closed || operation == 0L || reducer != null) return
        val peer = peerProfile ?: return
        try {
            val active = reducerFactory(CapabilityIntentV2Config(
                generation = generation,
                productCapabilities = sourceProfile.axes.capabilityBits,
                peerCapabilities = peer.peerProfile.capabilityBits,
                side = SIDE_OFFERER,
                desiredPeerRole = IntentV2Role.Sink,
                resolved = localIntent,
            ))
            reducer = active
            execute(active.apply(CapabilityIntentV2Event(
                type = EVENT_PEER_HELLO,
                generation = generation,
                version = VERSION,
                hasVersion = true,
            )))
        } catch (_: Exception) {
            fail("capability intent reducer creation failed")
        } catch (_: LinkageError) {
            fail("capability intent native runtime unavailable")
        }
    }

    private fun execute(effects: List<CapabilityIntentV2Effect>) {
        for (effect in effects) {
            if (closed) return
            when (effect.kind) {
                CapabilityIntentV2EffectKind.SendOffer,
                CapabilityIntentV2EffectKind.SendCommit -> send(effect)
                CapabilityIntentV2EffectKind.Committed -> {
                    if (!validBinding(effect)) return fail("invalid source capability binding")
                    committed = true
                }
                CapabilityIntentV2EffectKind.Connected -> {
                    if (!committed || !validBinding(effect)) {
                        return fail("source capability connected without commit")
                    }
                    finish(true)
                }
                CapabilityIntentV2EffectKind.Rejected -> fail(
                    "Rust source capability rejected input: ${effect.reason}")
                CapabilityIntentV2EffectKind.Fatal -> fail(
                    "Rust source capability fatal: ${effect.reason}")
                CapabilityIntentV2EffectKind.SendSelection -> fail(
                    "offerer emitted selector-only effect")
            }
        }
    }

    private fun send(effect: CapabilityIntentV2Effect) {
        val message = CapabilityIntentV2WireMessage(
            kind = when (effect.kind) {
                CapabilityIntentV2EffectKind.SendOffer -> CapabilityIntentV2WireKind.Offer
                CapabilityIntentV2EffectKind.SendCommit -> CapabilityIntentV2WireKind.Commit
                else -> return fail("invalid source send effect")
            },
            generation = effect.generation,
            negotiationVersion = effect.negotiationVersion,
            offererRole = effect.offererRole ?: return fail("missing offerer role"),
            selectorRole = effect.selectorRole ?: return fail("missing selector role"),
            projection = effect.projection ?: return fail("missing projection"),
            transport = effect.transport ?: return fail("missing transport"),
            resolved = effect.resolved ?: return fail("missing resolved intent"),
        )
        val encoded = CapabilityIntentV2Native.encodeWire(message)
            ?: return fail("source intent encode failed")
        if (!sendControl(encoded)) fail("source intent send failed", StandardSourceSessionFailure.Network)
    }

    private fun validBinding(effect: CapabilityIntentV2Effect): Boolean =
        effect.localRole == IntentV2Role.Source && effect.peerRole == IntentV2Role.Sink &&
            effect.negotiated && effect.resolved == localIntent

    private fun finish(success: Boolean) {
        val ownedOperation = operation
        val callback = complete
        operation = 0
        complete = null
        if (ownedOperation != 0L) callback?.invoke(ownedOperation, success)
    }

    private fun fail(
        reason: String,
        classification: StandardSourceSessionFailure = StandardSourceSessionFailure.ProtocolIncompatible,
    ) {
        if (closed) return
        log(reason)
        fatal(reason, classification)
        close()
    }

    override fun close() {
        if (closed && reducer == null) return
        closed = true
        val active = reducer
        active?.close()
        if (reducer === active) reducer = null
        complete = null
        operation = 0
    }

    private fun ProductCapabilityProfileV2.sourceIntent(): IntentV2Resolved {
        val value = axes
        return IntentV2Resolved(
            IntentV2Role.Source,
            value.sourceTopologyBits.singleAxis(
                IntentV2Bits.SOURCE_EXTEND to IntentV2SourceTopology.Extend,
                IntentV2Bits.SOURCE_MIRROR to IntentV2SourceTopology.Mirror,
                IntentV2Bits.SOURCE_PRIMARY to IntentV2SourceTopology.Primary,
                IntentV2Bits.SOURCE_APPLICATION to IntentV2SourceTopology.Application,
            ),
            value.sinkPresentationBits.singleAxis(
                IntentV2Bits.SINK_WINDOWED to IntentV2SinkPresentation.Windowed,
                IntentV2Bits.SINK_FULLSCREEN to IntentV2SinkPresentation.Fullscreen,
                IntentV2Bits.SINK_PICTURE_IN_PICTURE to IntentV2SinkPresentation.PictureInPicture,
            ),
            value.inputPolicyBits.singleAxis(
                IntentV2Bits.INPUT_VIEW_ONLY to IntentV2InputPolicy.ViewOnly,
                IntentV2Bits.INPUT_REMOTE_CONTROL to IntentV2InputPolicy.RemoteControl,
                IntentV2Bits.INPUT_REQUEST_CONTROL to IntentV2InputPolicy.RequestControl,
            ),
            value.transportPreferenceBits.singleAxis(
                IntentV2Bits.TRANSPORT_RELIABLE to IntentV2Transport.Reliable,
                IntentV2Bits.TRANSPORT_LOWEST_LATENCY to IntentV2Transport.LowestLatency,
                IntentV2Bits.TRANSPORT_AUTOMATIC to IntentV2Transport.Automatic,
            ),
            value.topologyBits.singleAxis(
                IntentV2Bits.TOPOLOGY_DIRECT to IntentV2Topology.Direct,
                IntentV2Bits.TOPOLOGY_LOCAL_MULTI_PEER to IntentV2Topology.LocalMultiPeer,
                IntentV2Bits.TOPOLOGY_RELAYED to IntentV2Topology.Relayed,
            ),
        )
    }

    private fun <T> Long.singleAxis(vararg values: Pair<Long, T>): T =
        values.singleOrNull { it.first == this }?.second
            ?: error("source profile must select exactly one value per intent axis")

    companion object {
        private const val VERSION = 2
        private const val SIDE_OFFERER = 1
        private const val EVENT_PEER_HELLO = 1
        private const val EVENT_SELECTION = 3
    }
}
