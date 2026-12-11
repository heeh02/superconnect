package com.superconnect.receiver

internal object StandardSourceMediaLedgerNative {
    init {
        val explicit = System.getProperty("superconnect.wire.library")
        if (explicit.isNullOrBlank()) System.loadLibrary("superconnect_wire") else System.load(explicit)
        check(nativeAbiVersion() == 1) { "unsupported Standard source media ledger ABI" }
    }

    external fun nativeAbiVersion(): Int
    external fun nativeNew(maxPending: Int, generation: Long, firstToken: Long): Long
    external fun nativeEncoded(
        handle: Long, generation: Long, sourceFrameId: Long, encodedBytes: Long, encodedAt: Long,
    ): LongArray
    external fun nativeTerminal(
        handle: Long, generation: Long, token: Long, terminal: Int, dropReason: Int,
    ): LongArray
    external fun nativeDisconnect(handle: Long, generation: Long): LongArray
    external fun nativeSnapshot(handle: Long): LongArray
    external fun nativeFree(handle: Long)
}

internal data class StandardSourceMediaLedgerSnapshot(
    val active: Boolean,
    val faulted: Boolean,
    val streamEpoch: Long,
    val encoded: Long,
    val reliableSubmitted: Long,
    val auxiliarySubmitted: Long,
    val dropped: Long,
    val pending: Long,
) {
    val isConserved: Boolean get() =
        encoded == reliableSubmitted + auxiliarySubmitted + dropped + pending
}

/** Serial Standard adapter. Every encoded AU receives one Rust token and exactly one terminal. */
internal class StandardSourceMediaLedger(
    private val streamEpoch: Long,
    maxPending: Int,
    private val freeHandle: (Long) -> Unit = StandardSourceMediaLedgerNative::nativeFree,
) : AutoCloseable {
    private var handle = StandardSourceMediaLedgerNative.nativeNew(maxPending, streamEpoch, 1)
    private var closedSnapshot: StandardSourceMediaLedgerSnapshot? = null

    init { check(handle != 0L) { "Rust Standard source media ledger was not created" } }

    @Synchronized fun record(sourceFrameId: Long, encodedBytes: Int, encodedAt: Long): Long? {
        check(handle != 0L && closedSnapshot == null) { "Standard source media ledger is closed" }
        val outcome = StandardSourceMediaLedgerNative.nativeEncoded(
            handle, streamEpoch, sourceFrameId, encodedBytes.toLong(), encodedAt.coerceAtLeast(1),
        )
        validate(outcome)
        return when (outcome[TYPE].toInt()) {
            OUTCOME_PENDING -> outcome[TOKEN].takeIf { it > 0 }
            OUTCOME_DROPPED -> null
            else -> error("Rust Standard media ledger rejected encoded AU: ${outcome[ERROR]}")
        }
    }

    @Synchronized fun submitted(token: Long) = terminal(token, TERMINAL_RELIABLE, 0)

    @Synchronized fun dropped(token: Long, reason: Int) =
        terminal(token, TERMINAL_DROPPED, reason)

    @Synchronized fun snapshot(): StandardSourceMediaLedgerSnapshot =
        if (handle == 0L) checkNotNull(closedSnapshot) else snapshotLocked()

    @Synchronized override fun close() {
        if (handle == 0L) return
        if (closedSnapshot == null) {
            check(streamEpoch < Long.MAX_VALUE) { "Standard source stream epoch exhausted" }
            val disconnect = StandardSourceMediaLedgerNative.nativeDisconnect(handle, streamEpoch + 1)
            validate(disconnect)
            check(disconnect[TYPE].toInt() == OUTCOME_ADVANCED && disconnect[ERROR] == 0L) {
                "Rust Standard media ledger failed to drain pending AUs"
            }
            val final = snapshotLocked()
            check(final.isConserved && final.pending == 0L) {
                "Standard source media ledger is not quiescent"
            }
            closedSnapshot = final
        }
        val owned = handle
        freeHandle(owned)
        handle = 0
    }

    private fun terminal(token: Long, terminal: Int, dropReason: Int) {
        check(handle != 0L && closedSnapshot == null && token > 0)
        val outcome = StandardSourceMediaLedgerNative.nativeTerminal(
            handle, streamEpoch, token, terminal, dropReason,
        )
        validate(outcome)
        check(outcome[TYPE].toInt() == OUTCOME_TERMINAL && outcome[ERROR] == 0L &&
            outcome[TOKEN] == token) { "Rust Standard media terminal rejected" }
    }

    private fun snapshotLocked(): StandardSourceMediaLedgerSnapshot {
        val raw = StandardSourceMediaLedgerNative.nativeSnapshot(handle)
        check(raw.size == SNAPSHOT_FIELDS && raw[8] == 1L)
        return StandardSourceMediaLedgerSnapshot(
            active = raw[0] == 1L,
            faulted = raw[1] == 1L,
            streamEpoch = raw[2],
            encoded = raw[3],
            reliableSubmitted = raw[4],
            auxiliarySubmitted = raw[5],
            dropped = raw[6],
            pending = raw[7],
        ).also { check(it.isConserved && !it.faulted) }
    }

    private fun validate(outcome: LongArray) {
        check(outcome.size == OUTCOME_FIELDS && outcome[6] == 1L) {
            "invalid Rust Standard media ledger outcome"
        }
    }

    companion object {
        const val DROP_BACKPRESSURE = 2
        const val DROP_INVALID_ACCESS_UNIT = 3
        const val DROP_ROUTE_UNAVAILABLE = 4
        const val DROP_DISCONNECTED = 11
        private const val TERMINAL_RELIABLE = 1
        private const val TERMINAL_DROPPED = 3
        private const val OUTCOME_PENDING = 1
        private const val OUTCOME_DROPPED = 2
        private const val OUTCOME_TERMINAL = 3
        private const val OUTCOME_ADVANCED = 4
        private const val TYPE = 0
        private const val ERROR = 1
        private const val TOKEN = 4
        private const val OUTCOME_FIELDS = 7
        private const val SNAPSHOT_FIELDS = 9
    }
}
