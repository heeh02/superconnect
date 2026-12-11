package com.superconnect.receiver

/** One authorization-operation epoch, advanced only when access is fenced or the owner closes. */
internal class CommercialRuntimeOperationFence {
    private val lock = Any()
    private var generation = 0L

    fun snapshot(): Long = synchronized(lock) { generation }

    fun advance(): Long = synchronized(lock) {
        check(generation < Long.MAX_VALUE) { "runtime authorization generation exhausted" }
        ++generation
    }

    fun advanceIfCurrent(expected: Long): Long? = synchronized(lock) {
        if (generation != expected) return@synchronized null
        check(generation < Long.MAX_VALUE) { "runtime authorization generation exhausted" }
        ++generation
    }

    fun isCurrent(expected: Long): Boolean = synchronized(lock) { generation == expected }

    /** Performs a persistence or callback action atomically with generation invalidation. */
    fun commitIfCurrent(expected: Long, commit: () -> Unit): Boolean = synchronized(lock) {
        if (generation != expected) return@synchronized false
        commit()
        true
    }
}
