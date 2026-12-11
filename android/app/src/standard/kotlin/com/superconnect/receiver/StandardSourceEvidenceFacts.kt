package com.superconnect.receiver

internal data class StandardSourceConnectionBinding(
    val localPeerId: String,
    val remotePeerId: String,
    val targetHost: String,
    val targetPort: Int,
)

internal data class StandardSourceEvidenceSnapshot(
    val session: StandardSourceSessionSnapshot,
    val binding: StandardSourceConnectionBinding,
    val inputPolicy: IntentV2InputPolicy,
    val transportBindingSha256: String,
    val ledger: StandardSourceMediaLedgerSnapshot,
)

internal data class StandardSourceEvidenceSeed(
    val session: StandardSourceSessionSnapshot,
    val binding: StandardSourceConnectionBinding,
    val inputPolicy: IntentV2InputPolicy,
    val transportBindingSha256: String,
) {
    fun complete(ledger: StandardSourceMediaLedgerSnapshot) =
        StandardSourceEvidenceSnapshot(session, binding, inputPolicy, transportBindingSha256, ledger)
}

internal data class StandardSourceEvidenceState(
    val terminal: Boolean,
    val session: StandardSourceSessionSnapshot,
    val resolvedIntent: IntentV2Resolved?,
    val remotePeerId: String?,
    val generation: Long,
)

internal fun standardSourceEvidenceSnapshot(
    state: () -> StandardSourceEvidenceState,
    endpoint: StandardSourceEndpoint,
    localPeerId: String,
    sampleBinding: () -> String?,
    media: () -> StandardSourceMediaLedgerSnapshot?,
): StandardSourceEvidenceSnapshot? {
    val first = state()
    if (first.terminal || first.session.phase != StandardSourceSessionPhase.Streaming) return null
    val binding = sampleBinding() ?: return null
    val seed = standardSourceEvidenceSeed(first.terminal, localPeerId, first.remotePeerId,
        endpoint, first.session, first.resolvedIntent, binding) ?: return null
    val result = seed.complete(media() ?: return null)
    val verifiedBinding = sampleBinding() ?: return null
    val current = state()
    return result.takeIf { !current.terminal &&
        current.session.phase == StandardSourceSessionPhase.Streaming &&
        current.generation == seed.session.generation &&
        verifiedBinding == seed.transportBindingSha256
    }
}

internal fun StandardSourceSessionMediaOwner.snapshotForTesting(): StandardSourceMediaLedgerSnapshot? = snapshot()

internal fun standardSourceEvidenceSeed(
    terminal: Boolean,
    localPeerId: String,
    remotePeerId: String?,
    endpoint: StandardSourceEndpoint,
    session: StandardSourceSessionSnapshot,
    resolvedIntent: IntentV2Resolved?,
    transportBindingSha256: String?,
): StandardSourceEvidenceSeed? {
    if (terminal || session.phase != StandardSourceSessionPhase.Streaming || remotePeerId == null ||
        resolvedIntent == null || transportBindingSha256 == null) {
        return null
    }
    return StandardSourceEvidenceSeed(
        session,
        StandardSourceConnectionBinding(localPeerId, remotePeerId, endpoint.host, endpoint.port),
        resolvedIntent.inputPolicy,
        transportBindingSha256,
    )
}
