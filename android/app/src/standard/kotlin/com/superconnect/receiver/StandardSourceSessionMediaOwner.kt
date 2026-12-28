package com.superconnect.receiver

/** Media lifetime nested below one Ready source Session; it never owns permission or projection. */
internal class StandardSourceSessionMediaOwner(
    private val send: (ByteArray) -> Boolean,
    private val keyframe: () -> Unit,
    private val fatal: (String, StandardSourceSessionFailure) -> Unit,
    private val submitted: () -> Unit,
    private val frame: (Int, Int, ByteArray) -> ByteArray,
    private val recoveryAnchor: (Long) -> StandardSourcePreparedRecovery? = { null },
    private val recoverySubmitted: (MediaRecoveryIdentity) -> Unit = {},
    private val sendControl: (ByteArray, ByteArray?) -> Boolean = { payload, video ->
        withSourceControlFrame(payload, video, frame, send)
    },
    private val beforeSnapshot: () -> Unit = {},
    private val writerFactory: (Long) -> StandardSourceMediaWriter = { streamEpoch ->
        StandardSourceMediaWriter(streamEpoch, send = send, frame = frame, requestKeyframe = keyframe,
            fatal = fatal, submitted = submitted, recoveryAnchor = recoveryAnchor,
            recoverySubmitted = recoverySubmitted, sendControl = sendControl)
    },
) : AutoCloseable {
    private val lock = Any()
    private var writer: StandardSourceMediaWriter? = null
    private var busy = false
    private var closing = false
    private var closed = false

    fun begin(
        streamEpoch: Long,
        configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit,
    ): Boolean {
        synchronized(lock) {
            if (closed || closing || busy || streamEpoch <= 0 || writer != null) return false
            busy = true
        }
        try {
            val created = try { writerFactory(streamEpoch) } catch (_: Throwable) { return false }
            val mayStart = synchronized(lock) {
                writer = created
                !closing
            }
            val started = mayStart && try {
                created.start(configuration, configured)
            } catch (_: Throwable) {
                false
            }
            if (started && synchronized(lock) { !closing }) return true
            cleanupFailedStart(created)
            return false
        } finally {
            synchronized(lock) { busy = false }
        }
    }

    fun offer(accessUnit: StandardEncodedAccessUnit): Boolean {
        val owned = synchronized(lock) {
            if (closed || closing || busy) return false
            val exact = writer ?: return false
            busy = true
            exact
        }
        return try { owned.offer(accessUnit) } finally {
            synchronized(lock) { busy = false }
        }
    }

    fun reconfigure(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean {
        val owned = synchronized(lock) {
            if (closed || closing || busy) return false
            val exact = writer ?: return false
            busy = true
            exact
        }
        return try { owned.reconfigure(configuration, configured) }
        finally { synchronized(lock) { busy = false } }
    }

    fun resumeAfterReconfigure(): Boolean {
        val owned = synchronized(lock) {
            if (closed || closing || busy) return false
            val exact = writer ?: return false
            busy = true
            exact
        }
        return try { owned.resumeAfterReconfigure() }
        finally { synchronized(lock) { busy = false } }
    }

    /**
     * Sampling must not block the first new AU after a long still display. The writer serializes
     * ledger reads with finalization and retains its closed snapshot. Recheck ownership afterwards
     * so a late read cannot publish for a retired writer. Never nest the two owners' locks.
     */
    fun snapshot(): StandardSourceMediaLedgerSnapshot? {
        val owned = synchronized(lock) {
            if (closed || closing || busy) return null
            writer ?: return null
        }
        beforeSnapshot()
        val result = owned.snapshot()
        return synchronized(lock) {
            result.takeIf { !closed && !closing && writer === owned }
        }
    }

    override fun close() {
        val owned = synchronized(lock) {
            if (closed) return
            closing = true
            check(!busy) { "media owner cleanup is pending" }
            busy = true
            writer
        }
        var released = false
        try {
            owned?.close()
            released = true
        } finally {
            synchronized(lock) {
                if (released) {
                    if (writer === owned) writer = null
                    closed = true
                }
                busy = false
            }
        }
    }

    private fun cleanupFailedStart(created: StandardSourceMediaWriter) {
        val released = runCatching { created.close() }.isSuccess
        if (released) synchronized(lock) {
            if (writer === created) writer = null
        }
    }
}
