package com.superconnect.receiver

import java.security.MessageDigest

/** Product-neutral projection of live receiver owners; edition adapters decide whether to consume it. */
internal class ReceiverRuntimeFactsOwner(
    private val localPeerId: () -> String,
    private val sessionHost: () -> ReceiverSessionHost?,
    private val progress: ReceiverProgressRuntime,
    private val input: () -> InputSender?,
) {
    @Volatile private var sessionGeneration = 0L
    private val lock = Any()
    private var streamEpoch = 0L

    val provider: () -> ProductReceiverRuntimeFacts? get() = ::snapshot

    fun authorized(generation: Long, active: Boolean) {
        input()?.let { sender ->
            if (active) sender.beginRuntimeSession(generation) else sender.endRuntimeSession(generation)
        }
        if (active) begin(generation) else end(generation)
    }

    fun begin(generation: Long) {
        if (generation <= 0) return
        if (generation != sessionGeneration) synchronized(lock) { streamEpoch = 0 }
        sessionGeneration = generation
    }

    fun end(generation: Long) {
        if (generation != sessionGeneration) return
        sessionGeneration = 0
        synchronized(lock) { streamEpoch = 0 }
    }

    fun observeStreamEpoch(value: Long) {
        if (value > 0) synchronized(lock) {
            streamEpoch = when (streamEpoch) {
                0L, value -> value
                else -> -1L
            }
        }
    }

    fun snapshot(): ProductReceiverRuntimeFacts? = synchronized(lock) {
        val generation = sessionGeneration
        val progressSnapshot = progress.snapshot()
        val inputSnapshot = input()?.runtimeFacts()
        val binding = sessionHost()?.activeBinding()
        if (generation <= 0 || streamEpoch <= 0 || progressSnapshot == null ||
            inputSnapshot == null || binding == null || binding.generation != generation) {
            return@synchronized null
        }
        ProductReceiverRuntimeFacts(
            sessionGeneration = generation,
            decoderGeneration = progressSnapshot.generation,
            streamEpoch = streamEpoch,
            activeOwnerCount = binding.activeOwnerCount,
            localPeerIdSha256 = sha256(localPeerId()),
            remotePeerIdSha256 = sha256(binding.remotePeerId),
            transportBindingSha256 = binding.transportBindingSha256,
            listenerOrigin = binding.listenerOrigin.name.lowercase(),
            inputPolicy = when (binding.inputPolicy) {
                IntentV2InputPolicy.ViewOnly -> "view_only"
                IntentV2InputPolicy.RemoteControl -> "remote_control"
                IntentV2InputPolicy.RequestControl -> "request_control"
            },
            receiverComplete = progressSnapshot.receiverCompleteCount,
            decoderSubmit = progressSnapshot.decoderSubmitCount,
            decoderOutput = progressSnapshot.decoderOutputCount,
            renderCalled = progressSnapshot.renderCalledCount,
            presented = progressSnapshot.presentedCount,
            input = inputSnapshot,
        )
    }

    private fun sha256(value: String): String = MessageDigest.getInstance("SHA-256")
        .digest(value.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(it) }
}
