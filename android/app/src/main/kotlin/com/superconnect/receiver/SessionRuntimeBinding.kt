package com.superconnect.receiver

import com.superconnect.protocol.Channel

internal data class SessionRuntimeBinding(
    val remotePeerId: String,
    val inputPolicy: IntentV2InputPolicy,
)

/** The receiver sends interactive data only after a committed control agreement.
 * A legacy or request-only peer can still receive diagnostics, but never IME or INPUT. */
internal fun receiverApplicationFrameAllowed(
    inputPolicy: IntentV2InputPolicy?, channel: Int, payload: ByteArray,
): Boolean {
    val interactive = inputPolicy == IntentV2InputPolicy.RemoteControl
    return when (channel) {
        Channel.INPUT.value -> interactive
        Channel.CONTROL.value -> when (ControlEnvelopeNative.decode(payload)?.kind) {
            ControlEnvelopeKind.Text, ControlEnvelopeKind.InputReset -> interactive
            ControlEnvelopeKind.ReceiverProgress, ControlEnvelopeKind.Bye -> true
            else -> false
        }
        else -> false
    }
}
