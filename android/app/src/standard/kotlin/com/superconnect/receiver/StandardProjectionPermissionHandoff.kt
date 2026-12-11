package com.superconnect.receiver

/** Process-scoped owner handoff while Android's MediaProjection consent Activity owns the UI. */
internal object StandardProjectionPermissionHandoff {
    internal data class Claim(
        val id: Long,
        val recoveryOwner: StandardSourceConnectionRecoveryOwner,
        val target: StandardSourceTarget,
    )

    private val lock = Any()
    private var next = 1L
    private var pending: Claim? = null
    private var cancelledId = 0L

    fun publish(owner: StandardSourceConnectionRecoveryOwner, target: StandardSourceTarget): Claim =
        synchronized(lock) {
            check(pending == null && cancelledId == 0L) {
                "projection permission request already active"
            }
            check(StandardSourceRecoveryDrain.isCurrent(owner)) {
                "projection permission owner must hold the process lease"
            }
            check(next > 0) { "projection permission identifier space exhausted" }
            val id = next
            next = if (next == Long.MAX_VALUE) 0 else next + 1
            Claim(id, owner, target).also { pending = it }
        }

    fun current(): Claim? = synchronized(lock) { pending }
    fun currentId(): Long? = synchronized(lock) { pending?.id ?: cancelledId.takeIf { it != 0L } }

    /** Returns matched + owner. A matched null owner is a cancelled OS result tombstone. */
    fun consumeResult(id: Long): Pair<Boolean, StandardSourceConnectionRecoveryOwner?> =
        synchronized(lock) {
            val value = pending
            when {
                value?.id == id -> {
                    pending = null
                    true to value.recoveryOwner
                }
                cancelledId == id -> {
                    cancelledId = 0
                    true to null
                }
                else -> false to null
            }
        }

    /** The platform consent Activity was never launched, so no late result can exist. */
    fun abortBeforeLaunch(id: Long): StandardSourceConnectionRecoveryOwner? = synchronized(lock) {
        val value = pending?.takeIf { it.id == id } ?: return@synchronized null
        pending = null
        value.recoveryOwner
    }

    /** Keeps a tombstone until the already-launched OS Activity returns its untagged result. */
    fun cancel(id: Long): StandardSourceConnectionRecoveryOwner? = synchronized(lock) {
        val value = pending?.takeIf { it.id == id } ?: return@synchronized null
        pending = null
        cancelledId = id
        value.recoveryOwner
    }

    fun hasCurrent(): Boolean = synchronized(lock) { pending != null || cancelledId != 0L }
}
