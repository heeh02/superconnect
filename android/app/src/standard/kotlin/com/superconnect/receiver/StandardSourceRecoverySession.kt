package com.superconnect.receiver

internal interface StandardSourceRecoverySession : AutoCloseable {
    var onSnapshot: ((StandardSourceSessionSnapshot) -> Unit)?
    var onKeyframeRequested: (() -> Unit)?
    var onPong: ((Long) -> Unit)?
    var onMediaSubmitted: (() -> Unit)?
    fun start()
    fun snapshot(): StandardSourceSessionSnapshot
    fun beginMedia(
        streamEpoch: Long,
        configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit,
    ): Boolean
    /** Queue same-session decoder geometry metadata without replacing the authenticated session. */
    fun reconfigureMedia(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean = false
    /** Resume access-unit admission after the replacement encoder is active. */
    fun resumeMedia(): Boolean = false
    /** True accepts ownership of [accessUnit]; false leaves it with the caller. */
    fun submitMedia(accessUnit: StandardEncodedAccessUnit): Boolean
    fun mediaActivitySnapshot(): StandardSourceMediaLedgerSnapshot? = null
    fun sendHeartbeat(sequence: Long): Boolean
    fun evidenceSnapshot(): StandardSourceEvidenceSnapshot?
    fun closeAndDrain(timeoutMs: Long): Boolean { close(); return true }
}
