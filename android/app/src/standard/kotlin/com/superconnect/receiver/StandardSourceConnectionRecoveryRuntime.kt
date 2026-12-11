package com.superconnect.receiver

internal enum class StandardSourceConnectionFailure(val nativeValue: Int) {
    NetworkDown(1), NetworkUnreachable(2), PathLost(3), AddressChanged(4), Timeout(5),
    AuthenticationRejected(6), ProtocolIncompatible(7), UserCancelled(8),
}

internal enum class StandardSourceConnectionTerminal(val nativeValue: Int) {
    AuthenticationRejected(1), ProtocolIncompatible(2), UserCancelled(3),
    RecoveryWindowExpired(4), IdentifierSpaceExhausted(5);

    companion object {
        fun fromNative(value: Int): StandardSourceConnectionTerminal =
            entries.singleOrNull { it.nativeValue == value }
                ?: error("invalid Rust connection terminal")
    }
}

internal sealed interface StandardSourceConnectionRecoveryEffect {
    data class RefreshDiscovery(val generation: Long) : StandardSourceConnectionRecoveryEffect
    data class WaitForPath(val afterGeneration: Long) : StandardSourceConnectionRecoveryEffect
    data class Dial(
        val attempt: Long,
        val endpoint: Long,
        val defaultRoute: Boolean,
    ) : StandardSourceConnectionRecoveryEffect
    data class CancelAttempt(val attempt: Long) : StandardSourceConnectionRecoveryEffect
    data class ArmTimer(
        val token: Long,
        val recoveryWindow: Boolean,
        val delayMs: Long,
    ) : StandardSourceConnectionRecoveryEffect
    data class CancelTimer(val token: Long) : StandardSourceConnectionRecoveryEffect
    data class CloseSession(val session: Long) : StandardSourceConnectionRecoveryEffect
    data class Recovering(val reason: Int) : StandardSourceConnectionRecoveryEffect
    data class Connected(val session: Long) : StandardSourceConnectionRecoveryEffect
    data class Terminal(val reason: StandardSourceConnectionTerminal) : StandardSourceConnectionRecoveryEffect
}

internal data class StandardSourceConnectionRecoverySnapshot(
    val phase: Int,
    val pathGeneration: Long,
    val discoveryGeneration: Long?,
    val attempt: Long?,
    val retryTimer: Long?,
    val recoveryTimer: Long?,
    val session: Long?,
)

/** Serialized owner of one Rust ScConnectionRecovery handle. */
internal class StandardSourceConnectionRecoveryRuntime(
    firstRequestId: Long = (System.nanoTime() and Long.MAX_VALUE).coerceAtLeast(1),
    private val freeHandle: (Long) -> Unit = StandardSourceConnectionRecoveryNative::nativeFree,
) : AutoCloseable {
    private var handle = StandardSourceConnectionRecoveryNative.nativeNew(firstRequestId)
    private var closed = false

    init { check(handle != 0L) { "Rust connection recovery handle was not created" } }

    @Synchronized fun start() = apply(START)
    @Synchronized fun pathChanged(generation: Long, available: Boolean, defaultRouteReady: Boolean) =
        apply(PATH_CHANGED, value = when {
            !available -> PATH_UNAVAILABLE
            defaultRouteReady -> PATH_AVAILABLE_DEFAULT
            else -> PATH_AVAILABLE_PREFERRED
        }, generation = generation)
    @Synchronized fun endpointObserved(generation: Long, endpoint: Long) =
        apply(ENDPOINT_OBSERVED, generation = generation, endpoint = endpoint)
    @Synchronized fun discoveryUnavailable(generation: Long) =
        apply(DISCOVERY_UNAVAILABLE, generation = generation)
    @Synchronized fun dialStarted(attempt: Long) = apply(DIAL_STARTED, attempt = attempt)
    @Synchronized fun dialFailed(attempt: Long, failure: StandardSourceConnectionFailure) =
        apply(DIAL_FAILED, value = failure.nativeValue, attempt = attempt)
    @Synchronized fun dialSucceeded(attempt: Long) = apply(DIAL_SUCCEEDED, attempt = attempt)
    @Synchronized fun timerFired(token: Long) = apply(TIMER_FIRED, timer = token)
    @Synchronized fun heartbeatExpired(session: Long) =
        apply(HEARTBEAT_EXPIRED, session = session)
    @Synchronized fun connectionLost(session: Long, failure: StandardSourceConnectionFailure) =
        apply(CONNECTION_LOST, value = failure.nativeValue, session = session)
    @Synchronized fun userDisconnected() = apply(USER_DISCONNECTED)

    @Synchronized fun snapshot(): StandardSourceConnectionRecoverySnapshot {
        requireOpen()
        val raw = StandardSourceConnectionRecoveryNative.nativeSnapshot(handle)
        check(raw.size == SNAPSHOT_FIELDS && raw.last() == 1L) {
            "invalid Rust connection recovery snapshot"
        }
        fun optional(index: Int) = raw[index].takeUnless { it == 0L }
        return StandardSourceConnectionRecoverySnapshot(
            phase = raw[0].toInt(),
            pathGeneration = raw[1],
            discoveryGeneration = optional(2),
            attempt = optional(3),
            retryTimer = optional(4),
            recoveryTimer = optional(5),
            session = optional(6),
        )
    }

    @Synchronized override fun close() {
        if (closed) return
        val owned = handle
        freeHandle(owned)
        handle = 0; closed = true
    }

    private fun apply(
        type: Int,
        value: Int = 0,
        generation: Long = 0,
        endpoint: Long = 0,
        attempt: Long = 0,
        timer: Long = 0,
        session: Long = 0,
    ): List<StandardSourceConnectionRecoveryEffect> {
        requireOpen()
        val raw = StandardSourceConnectionRecoveryNative.nativeApply(
            handle, type, value, generation, endpoint, attempt, timer, session,
        )
        check(raw.isNotEmpty() && raw[0] in 0..MAX_EFFECTS.toLong() &&
            raw.size == 1 + raw[0].toInt() * EFFECT_FIELDS) {
            "invalid Rust connection recovery effect batch"
        }
        return (0 until raw[0].toInt()).map { index ->
            val offset = 1 + index * EFFECT_FIELDS
            decode(raw, offset)
        }
    }

    private fun decode(raw: LongArray, offset: Int): StandardSourceConnectionRecoveryEffect {
        val type = raw[offset].toInt()
        val value = raw[offset + 1].toInt()
        val generation = raw[offset + 2]
        val endpoint = raw[offset + 3]
        val attempt = raw[offset + 4]
        val timer = raw[offset + 5]
        val session = raw[offset + 6]
        val delay = raw[offset + 7]
        return when (type) {
            EFFECT_REFRESH_DISCOVERY -> StandardSourceConnectionRecoveryEffect.RefreshDiscovery(generation)
            EFFECT_WAIT_FOR_PATH -> StandardSourceConnectionRecoveryEffect.WaitForPath(generation)
            EFFECT_DIAL -> StandardSourceConnectionRecoveryEffect.Dial(attempt, endpoint, value == 2)
            EFFECT_CANCEL_ATTEMPT -> StandardSourceConnectionRecoveryEffect.CancelAttempt(attempt)
            EFFECT_ARM_TIMER -> StandardSourceConnectionRecoveryEffect.ArmTimer(
                timer, recoveryWindow = value == 2, delayMs = delay,
            )
            EFFECT_CANCEL_TIMER -> StandardSourceConnectionRecoveryEffect.CancelTimer(timer)
            EFFECT_CLOSE_SESSION -> StandardSourceConnectionRecoveryEffect.CloseSession(session)
            EFFECT_RECOVERING -> StandardSourceConnectionRecoveryEffect.Recovering(value)
            EFFECT_CONNECTED -> StandardSourceConnectionRecoveryEffect.Connected(session)
            EFFECT_TERMINAL -> StandardSourceConnectionRecoveryEffect.Terminal(
                StandardSourceConnectionTerminal.fromNative(value),
            )
            else -> error("invalid Rust connection recovery effect")
        }
    }

    private fun requireOpen() = check(!closed && handle != 0L) {
        "connection recovery runtime is closed"
    }

    private companion object {
        const val START = 1
        const val PATH_CHANGED = 2
        const val ENDPOINT_OBSERVED = 3
        const val DISCOVERY_UNAVAILABLE = 4
        const val DIAL_STARTED = 5
        const val DIAL_FAILED = 6
        const val DIAL_SUCCEEDED = 7
        const val TIMER_FIRED = 8
        const val HEARTBEAT_EXPIRED = 9
        const val CONNECTION_LOST = 10
        const val USER_DISCONNECTED = 11
        const val PATH_UNAVAILABLE = 1
        const val PATH_AVAILABLE_PREFERRED = 2
        const val PATH_AVAILABLE_DEFAULT = 3
        const val EFFECT_REFRESH_DISCOVERY = 1
        const val EFFECT_WAIT_FOR_PATH = 2
        const val EFFECT_DIAL = 3
        const val EFFECT_CANCEL_ATTEMPT = 4
        const val EFFECT_ARM_TIMER = 5
        const val EFFECT_CANCEL_TIMER = 6
        const val EFFECT_CLOSE_SESSION = 7
        const val EFFECT_RECOVERING = 8
        const val EFFECT_CONNECTED = 9
        const val EFFECT_TERMINAL = 10
        const val MAX_EFFECTS = 8
        const val EFFECT_FIELDS = 8
        const val SNAPSHOT_FIELDS = 8
    }
}
