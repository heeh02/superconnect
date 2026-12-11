package com.superconnect.receiver

/** Immutable publication boundary between the recovery executor and Binder evidence readers. */
internal data class StandardSourceRecoveryEvidenceBinding(
    val admissionVersion: Long,
    val driver: StandardSourceRecoverySession,
    val recoverySession: Long,
    val reducerSession: Long,
    val streamEpoch: Long,
    val routeIsCurrent: () -> Boolean,
    val routeAuthority: StandardSourceRouteAuthority,
)

internal class StandardSourceRecoveryEvidenceState {
    private val lock = Any()
    private var current: StandardSourceRecoveryEvidenceBinding? = null
    private var eligibilityVersion = 0L
    private var admittedVersion: Long? = null

    fun admit(): Long = synchronized(lock) {
        eligibilityVersion = standardSourceNextPositive(eligibilityVersion)
        current = null
        eligibilityVersion.also { admittedVersion = it }
    }

    fun publish(admissionVersion: Long, value: StandardSourceRecoveryEvidenceBinding?) = synchronized(lock) {
        if (admittedVersion == admissionVersion) {
            eligibilityVersion = standardSourceNextPositive(eligibilityVersion)
            current = value?.takeIf { it.admissionVersion == admissionVersion }
        }
    }

    fun revoke() = synchronized(lock) {
        eligibilityVersion = standardSourceNextPositive(eligibilityVersion)
        current = null
        admittedVersion = null
    }

    fun revoke(admissionVersion: Long) = synchronized(lock) {
        if (admittedVersion == admissionVersion) {
            eligibilityVersion = standardSourceNextPositive(eligibilityVersion)
            current = null
            admittedVersion = null
        }
    }

    fun snapshot(): StandardSourceEvidenceSnapshot? {
        val state = synchronized(lock) { current to eligibilityVersion }
        val captured = state.first ?: return null
        val routeVersion = captured.routeAuthority.evidenceVersionIfCurrent() ?: return null
        if (!captured.routeIsCurrent()) return null
        val sampled = captured.driver.evidenceSnapshot() ?: return null
        if (!captured.routeIsCurrent()) return null
        return synchronized(lock) {
            sampled.takeIf {
                eligibilityVersion == state.second && current === captured &&
                    admittedVersion == captured.admissionVersion &&
                    captured.routeAuthority.acceptsEvidenceVersion(routeVersion) &&
                    sampled.session.generation == captured.reducerSession &&
                    sampled.ledger.streamEpoch == captured.streamEpoch
            }
        }
    }
}
