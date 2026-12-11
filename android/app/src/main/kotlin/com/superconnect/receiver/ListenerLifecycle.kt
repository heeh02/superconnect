package com.superconnect.receiver

internal enum class ListenerRoute(val nativeValue: Int) {
    Wired(1), Wireless(2);

    companion object {
        fun fromNative(value: Long): ListenerRoute? = entries.firstOrNull { it.nativeValue.toLong() == value }
    }
}

internal enum class ListenerEventKind(val nativeValue: Int) {
    AppStarted(1),
    AppStopped(2),
    WirelessEndpointAvailable(3),
    WirelessEndpointChanged(4),
    WirelessEndpointUnavailable(5),
    BindSucceeded(6),
    BindFailed(7),
    TimerFired(8),
}

internal data class ListenerEvent(
    val kind: ListenerEventKind,
    val route: ListenerRoute? = null,
    val endpointGeneration: Long = 0,
    val attemptId: Long = 0,
    val timerToken: Long = 0,
)

internal enum class ListenerActionKind {
    StartListener,
    StopListener,
    ArmTimer,
    CancelTimer,
    Status,
}

internal enum class ListenerStatus(val nativeValue: Int) {
    AppStarted(1),
    AppStopped(2),
    Binding(3),
    Listening(4),
    RetryScheduled(5),
    EndpointUnavailable(6),
    RouteStopped(7),
    IdentifierSpaceExhausted(8);

    companion object {
        fun fromNative(value: Long): ListenerStatus? = entries.firstOrNull { it.nativeValue.toLong() == value }
    }
}

internal enum class ListenerPhase(val nativeValue: Int) {
    Stopped(1), Binding(2), Listening(3), WaitingRetry(4);

    companion object {
        fun fromNative(value: Long): ListenerPhase? = entries.firstOrNull { it.nativeValue.toLong() == value }
    }
}

internal data class ListenerAction(
    val kind: ListenerActionKind,
    val route: ListenerRoute? = null,
    val status: ListenerStatus? = null,
    val backoffStep: Int = 0,
    val endpointGeneration: Long = 0,
    val attemptId: Long = 0,
    val timerToken: Long = 0,
    val delayMs: Long = 0,
)

internal data class ListenerLifecycleSnapshot(
    val running: Boolean,
    val wirelessObservationGeneration: Long,
    val wirelessEndpointGeneration: Long,
    val wiredPhase: ListenerPhase,
    val wirelessPhase: ListenerPhase,
    val wiredAttemptId: Long,
    val wirelessAttemptId: Long,
    val wiredRetryToken: Long,
    val wirelessRetryToken: Long,
    val wiredBackoffStep: Int,
    val wirelessBackoffStep: Int,
)

/** Thin single-owner adapter: Rust alone decides start/stop/retry/generation transitions. */
internal class ListenerLifecycle(
    retryDelaysMs: LongArray = longArrayOf(1_000, 2_000, 5_000, 10_000),
) : AutoCloseable {
    private var handle = ListenerNative.nativeNew(retryDelaysMs)

    init { check(handle != 0L) { "Rust listener lifecycle handle was not created" } }

    @Synchronized
    fun apply(event: ListenerEvent): List<ListenerAction> {
        check(handle != 0L) { "listener lifecycle handle is closed" }
        validate(event)
        val raw = ListenerNative.nativeApply(
            handle, event.kind.nativeValue, event.route?.nativeValue ?: ROUTE_NONE,
            event.endpointGeneration, event.attemptId, event.timerToken,
        )
        check(raw.size == 1 + MAX_EFFECTS * EFFECT_FIELDS && raw[0] in 0..MAX_EFFECTS.toLong()) {
            "invalid Rust listener lifecycle effect record"
        }
        return (0 until raw[0].toInt()).map { decode(raw, 1 + it * EFFECT_FIELDS) }
    }

    @Synchronized
    fun snapshot(): ListenerLifecycleSnapshot {
        check(handle != 0L) { "listener lifecycle handle is closed" }
        val raw = ListenerNative.nativeSnapshot(handle)
        check(raw.size == SNAPSHOT_FIELDS && raw[0] in 0L..1L && raw[1] == 1L && raw[13] == 1L) {
            "invalid Rust listener lifecycle snapshot"
        }
        return ListenerLifecycleSnapshot(
            running = raw[0] == 1L,
            wirelessObservationGeneration = raw[2],
            wirelessEndpointGeneration = raw[3],
            wiredPhase = ListenerPhase.fromNative(raw[4]) ?: error("invalid wired listener phase"),
            wirelessPhase = ListenerPhase.fromNative(raw[5]) ?: error("invalid wireless listener phase"),
            wiredAttemptId = raw[6],
            wirelessAttemptId = raw[7],
            wiredRetryToken = raw[8],
            wirelessRetryToken = raw[9],
            wiredBackoffStep = raw[10].toInt(),
            wirelessBackoffStep = raw[11].toInt(),
        )
    }

    @Synchronized
    override fun close() {
        if (handle == 0L) return
        val owned = handle
        handle = 0
        ListenerNative.nativeFree(owned)
    }

    private fun validate(event: ListenerEvent) {
        require(event.endpointGeneration >= 0 && event.attemptId >= 0 && event.timerToken >= 0)
        when (event.kind) {
            ListenerEventKind.AppStarted, ListenerEventKind.AppStopped ->
                require(event.route == null && event.endpointGeneration == 0L &&
                    event.attemptId == 0L && event.timerToken == 0L)
            ListenerEventKind.WirelessEndpointAvailable,
            ListenerEventKind.WirelessEndpointChanged,
            ListenerEventKind.WirelessEndpointUnavailable ->
                require(event.route == ListenerRoute.Wireless && event.endpointGeneration > 0 &&
                    event.attemptId == 0L && event.timerToken == 0L)
            ListenerEventKind.BindSucceeded, ListenerEventKind.BindFailed ->
                require(event.route != null && event.endpointGeneration == 0L &&
                    event.attemptId > 0 && event.timerToken == 0L)
            ListenerEventKind.TimerFired ->
                require(event.route != null && event.endpointGeneration == 0L &&
                    event.attemptId == 0L && event.timerToken > 0)
        }
    }

    private fun decode(raw: LongArray, offset: Int): ListenerAction {
        val kind = when (raw[offset]) {
            1L -> ListenerActionKind.StartListener
            2L -> ListenerActionKind.StopListener
            3L -> ListenerActionKind.ArmTimer
            4L -> ListenerActionKind.CancelTimer
            5L -> ListenerActionKind.Status
            else -> error("unknown Rust listener lifecycle effect")
        }
        val route = when (raw[offset + 1]) {
            0L -> null
            else -> ListenerRoute.fromNative(raw[offset + 1])
                ?: error("invalid Rust listener route")
        }
        val status = when (raw[offset + 2]) {
            0L -> null
            else -> ListenerStatus.fromNative(raw[offset + 2])
                ?: error("invalid Rust listener status")
        }
        check(raw[offset + 3] in 0..Int.MAX_VALUE.toLong() &&
            raw.sliceArray(offset + 4..offset + 7).all { it >= 0 }) {
            "invalid Rust listener lifecycle effect fields"
        }
        return ListenerAction(
            kind, route, status, raw[offset + 3].toInt(), raw[offset + 4],
            raw[offset + 5], raw[offset + 6], raw[offset + 7],
        )
    }

    private companion object {
        const val ROUTE_NONE = 0
        const val MAX_EFFECTS = 8
        const val EFFECT_FIELDS = 8
        const val SNAPSHOT_FIELDS = 14
    }
}
