package com.superconnect.receiver

import com.superconnect.protocol.Channel

/** Opens and classifies source-side inbound bytes before any typed platform dispatch. */
internal class StandardSourceSecureIngress(
    private val reducer: SessionReducer,
    private val phase: () -> StandardSourceSessionPhase,
    private val effects: (List<SessionReducerEffect>) -> Unit,
    private val pong: (Long) -> Unit,
    private val peerStopped: () -> Unit,
    private val auth: (AuthWireMessage) -> Unit,
    private val hello: (SessionHelloMessage) -> Unit,
    private val receiverProgress: (ByteArray) -> Unit,
    private val keyframe: () -> Unit,
    private val recoveryAccepted: (MediaRecoveryIdentity) -> Unit,
    private val recoveryOutput: (MediaRecoveryIdentity) -> Unit,
    private val capabilityProfile: (ByteArray) -> Unit,
    private val capabilityIntent: (ByteArray) -> Unit,
    private val legacyCapability: () -> Unit,
    private val input: (ByteArray) -> Boolean,
    private val inputReset: (String) -> Unit,
    private val fail: (String, StandardSourceSessionFailure) -> Unit,
) {
    fun push(bytes: ByteArray) {
        try {
            // A socket read may contain the transition frame and the first frame from the
            // post-auth record stream. The Core ABI deliberately exposes only one frame per
            // push so the route for the current frame can complete (including record activation)
            // before the next buffered frame is opened. Keep asking with an empty input until
            // the decoder reports no pending frame; never split socket bytes in the adapter.
            var input = bytes
            while (true) {
                val frames = reducer.push(input)
                check(frames.size <= 1) { "Core exposed more than one inbound frame per push" }
                if (frames.isEmpty()) break
                frames.forEach { frame ->
                    try { route(frame) } finally { frame.payload.fill(0) }
                }
                if (phase() == StandardSourceSessionPhase.Failed ||
                    phase() == StandardSourceSessionPhase.Closed) break
                input = EMPTY_INPUT
            }
        } catch (_: Exception) {
            val pending = runCatching(reducer::drainEffects).getOrDefault(emptyList())
            if (pending.isEmpty()) fail(
                "malformed source control frame", StandardSourceSessionFailure.ProtocolIncompatible)
            else effects(pending)
        } finally { bytes.fill(0) }
    }

    private companion object {
        /** Explicit empty push advances coalesced Core decoder bytes without adding socket data. */
        val EMPTY_INPUT = ByteArray(0)
    }

    private fun route(frame: SecureInboundFrame) {
        if (frame.channel == Channel.INPUT.value) {
            // A connection waiting for the system capture prompt cannot accept gestures.
            if (phase() == StandardSourceSessionPhase.Streaming) input(frame.payload)
            return
        }
        if (frame.channel != Channel.CONTROL.value) return fail(
            "unexpected source inbound channel", StandardSourceSessionFailure.ProtocolIncompatible)
        val payload = frame.payload
        val envelope = frame.control ?: return fail(
            "missing source CONTROL classification", StandardSourceSessionFailure.ProtocolIncompatible)
        when (envelope.kind) {
            ControlEnvelopeKind.Pong, ControlEnvelopeKind.Bye, ControlEnvelopeKind.Ping -> {
                val control = SessionControlNative.nativeDecode(payload) ?: return fail(
                    "malformed source session control message",
                    StandardSourceSessionFailure.ProtocolIncompatible)
                when (control[0].toInt()) {
                    SessionControlNative.KIND_PONG -> pong(control[2])
                    SessionControlNative.KIND_BYE -> peerStopped()
                    else -> fail("unexpected source session control message",
                        StandardSourceSessionFailure.ProtocolIncompatible)
                }
            }
            ControlEnvelopeKind.Auth, ControlEnvelopeKind.AuthAck, ControlEnvelopeKind.PairSecret -> {
                if (!standardSourceConsumeAuthWire(payload, auth)) fail(
                    "malformed source auth message", StandardSourceSessionFailure.ProtocolIncompatible)
            }
            ControlEnvelopeKind.Hello, ControlEnvelopeKind.HelloAck -> {
                if (!standardSourceConsumeHelloWire(payload) { message ->
                    if (message.kind == SessionHelloWireNative.KIND_HELLO_ACK) hello(message)
                    else fail("unexpected source hello message",
                        StandardSourceSessionFailure.ProtocolIncompatible)
                }) fail("malformed source hello message", StandardSourceSessionFailure.ProtocolIncompatible)
            }
            ControlEnvelopeKind.ReceiverProgress -> receiverProgress(payload)
            ControlEnvelopeKind.AnchorAccepted -> MediaRecoveryNative.decode(
                payload, MediaRecoveryWireType.Accepted)?.let(recoveryAccepted)
                ?: fail("malformed anchor_accepted", StandardSourceSessionFailure.ProtocolIncompatible)
            ControlEnvelopeKind.AnchorOutput -> MediaRecoveryNative.decode(
                payload, MediaRecoveryWireType.Output)?.let(recoveryOutput)
                ?: fail("malformed anchor_output", StandardSourceSessionFailure.ProtocolIncompatible)
            ControlEnvelopeKind.RecoveryAnchor -> fail(
                "unexpected source recovery_anchor", StandardSourceSessionFailure.ProtocolIncompatible)
            ControlEnvelopeKind.RequestKeyframe -> {
                if (ReceiverProgressNative.nativeDecodeKeyframeRequest(payload) < 0) return fail(
                    "malformed keyframe request", StandardSourceSessionFailure.ProtocolIncompatible)
                if (phase() == StandardSourceSessionPhase.Ready ||
                    phase() == StandardSourceSessionPhase.Streaming) keyframe()
                else fail("keyframe request before Ready",
                    StandardSourceSessionFailure.ProtocolIncompatible)
            }
            ControlEnvelopeKind.CapabilityIntentProfileV2 -> capabilityProfile(payload)
            ControlEnvelopeKind.CapabilityIntentV2 -> capabilityIntent(payload)
            ControlEnvelopeKind.Capability -> legacyCapability()
            ControlEnvelopeKind.Error -> fail(
                "peer error reason=${envelope.detail}",
                standardSourcePeerErrorFailure(envelope.detail))
            ControlEnvelopeKind.InputReset -> InputOwnershipNative.nativeDecodeInputReset(payload)
                ?.let(inputReset)
                ?: fail("malformed source input reset", StandardSourceSessionFailure.ProtocolIncompatible)
            else -> fail("unexpected source control message",
                StandardSourceSessionFailure.ProtocolIncompatible)
        }
    }
}
