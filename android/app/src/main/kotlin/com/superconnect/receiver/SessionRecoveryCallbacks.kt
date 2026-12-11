package com.superconnect.receiver

/** Keeps recovery ingress and outbound replies at the Session control boundary. */
internal class SessionRecoveryCallbacks(
    private val sendControl: (MediaRecoveryWireType, MediaRecoveryIdentity) -> Unit,
) {
    var onAnchor: ((MediaRecoveryIdentity) -> Unit)? = null

    fun receiveAnchor(identity: MediaRecoveryIdentity) = onAnchor?.invoke(identity)

    fun send(type: MediaRecoveryWireType, identity: MediaRecoveryIdentity) =
        sendControl(type, identity)
}
