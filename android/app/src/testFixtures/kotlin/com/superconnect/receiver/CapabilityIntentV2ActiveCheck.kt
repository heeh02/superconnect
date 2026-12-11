package com.superconnect.receiver

private fun exactIntent(role: IntentV2Role) = IntentV2Resolved(
    role,
    IntentV2SourceTopology.Extend,
    IntentV2SinkPresentation.Windowed,
    IntentV2InputPolicy.RemoteControl,
    IntentV2Transport.Reliable,
    IntentV2Topology.Direct,
)

private fun reducer(generation: Long = 91) = CapabilityIntentV2Reducer(
    CapabilityIntentV2Config(
        generation = generation,
        productCapabilities = IntentV2Bits.ROLE_SINK or IntentV2Bits.SOURCE_EXTEND or
            IntentV2Bits.SINK_WINDOWED or IntentV2Bits.INPUT_REMOTE_CONTROL or
            IntentV2Bits.TRANSPORT_RELIABLE or IntentV2Bits.TOPOLOGY_DIRECT,
        peerCapabilities = IntentV2Bits.ROLE_SOURCE or IntentV2Bits.SOURCE_EXTEND or
            IntentV2Bits.SINK_WINDOWED or IntentV2Bits.INPUT_REMOTE_CONTROL or
            IntentV2Bits.TRANSPORT_RELIABLE or IntentV2Bits.TOPOLOGY_DIRECT,
        side = 2,
        desiredPeerRole = IntentV2Role.Source,
        resolved = exactIntent(IntentV2Role.Sink),
    ),
)

fun main() {
    reducer().use { active ->
        check(active.apply(CapabilityIntentV2Event(1, 91, 2, true)).isEmpty())
        val selection = active.apply(CapabilityIntentV2Event(
            2, 91, 2, true,
            IntentV2Role.Source, IntentV2Role.Sink,
            IntentV2SourceTopology.Extend, IntentV2Transport.Reliable,
            exactIntent(IntentV2Role.Source),
        ))
        check(selection.single().kind == CapabilityIntentV2EffectKind.SendSelection)
        val terminal = active.apply(CapabilityIntentV2Event(
            4, 91, 2, true,
            IntentV2Role.Source, IntentV2Role.Sink,
            IntentV2SourceTopology.Extend, IntentV2Transport.Reliable,
            exactIntent(IntentV2Role.Sink),
        ))
        check(terminal.map { it.kind } == listOf(
            CapabilityIntentV2EffectKind.Committed,
            CapabilityIntentV2EffectKind.Connected,
        ))
        val snapshot = active.snapshot()
        check(snapshot.binding?.negotiated == true)
        check(snapshot.binding?.intent == exactIntent(IntentV2Role.Sink))
    }
    reducer().use { active ->
        check(active.apply(CapabilityIntentV2Event(1, 91, 2, true)).isEmpty())
        val stale = active.apply(CapabilityIntentV2Event(
            2, 90, 2, true,
            IntentV2Role.Source, IntentV2Role.Sink,
            IntentV2SourceTopology.Extend, IntentV2Transport.Reliable,
            exactIntent(IntentV2Role.Source),
        ))
        check(stale.single().kind == CapabilityIntentV2EffectKind.Rejected)
        check(stale.single().reason == CapabilityIntentSemanticReason.StaleGeneration)
    }
    println("android_capability_intent_v2_active_ok")
}
