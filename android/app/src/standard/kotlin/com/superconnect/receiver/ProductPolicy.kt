package com.superconnect.receiver

/** Pure policy fact for the single Android Standard composition. */
internal object ProductPolicy {
    @JvmField val compositionMarker = "sc_android_standard_composition_v1"
    @JvmField val sourceViewOnlyContractMarker =
        "sc_view_only_contract_v1:mirror:windowed:view_only:reliable:direct"

    /** Standard accepts extend, mirror and primary source topology over reliable TCP. */
    val authorizedCapabilityBits: Long =
        (1L shl 1) or (1L shl 8) or (1L shl 9) or (1L shl 10) or (1L shl 16)

    /** Six-axis fact owned by the physical Standard composition. */
    val intentProductProfileV2: ProductCapabilityProfileV2 = ProductCapabilityProfileV2.create(
        localRoleBits = IntentV2Bits.ROLE_SINK,
        sourceTopologyBits = IntentV2Bits.SOURCE_EXTEND or IntentV2Bits.SOURCE_MIRROR or
            IntentV2Bits.SOURCE_PRIMARY,
        sinkPresentationBits = IntentV2Bits.SINK_WINDOWED,
        inputPolicyBits = IntentV2Bits.INPUT_REMOTE_CONTROL or IntentV2Bits.INPUT_VIEW_ONLY,
        transportPreferenceBits = IntentV2Bits.TRANSPORT_RELIABLE,
        topologyBits = IntentV2Bits.TOPOLOGY_DIRECT,
    ) ?: error("invalid Android Standard capability intent profile")

    /** Fixed Standard source contract used by real TCP/auth/v2 control. */
    val sourceWorkspaceProfileV2: ProductCapabilityProfileV2 = ProductCapabilityProfileV2.create(
        localRoleBits = IntentV2Bits.ROLE_SOURCE,
        sourceTopologyBits = IntentV2Bits.SOURCE_MIRROR,
        sinkPresentationBits = IntentV2Bits.SINK_WINDOWED,
        inputPolicyBits = IntentV2Bits.INPUT_VIEW_ONLY,
        transportPreferenceBits = IntentV2Bits.TRANSPORT_RELIABLE,
        topologyBits = IntentV2Bits.TOPOLOGY_DIRECT,
    ) ?: error("invalid Android Standard view-only source contract")

    /** Root-only test composition may opt into the already-defined RemoteControl axis. */
    fun sourceWorkspaceProfileV2(controlOptIn: Boolean): ProductCapabilityProfileV2 =
        if (!controlOptIn) sourceWorkspaceProfileV2 else ProductCapabilityProfileV2.create(
            localRoleBits = IntentV2Bits.ROLE_SOURCE,
            sourceTopologyBits = IntentV2Bits.SOURCE_MIRROR,
            sinkPresentationBits = IntentV2Bits.SINK_WINDOWED,
            inputPolicyBits = IntentV2Bits.INPUT_REMOTE_CONTROL,
            transportPreferenceBits = IntentV2Bits.TRANSPORT_RELIABLE,
            topologyBits = IntentV2Bits.TOPOLOGY_DIRECT,
        ) ?: error("invalid Android root control source contract")

    fun acceptsPeerLowLatency(peerRequested: Boolean): Boolean = peerRequested
}
