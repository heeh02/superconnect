package com.superconnect.receiver

import java.net.Socket
import java.util.concurrent.TimeUnit
import java.util.concurrent.locks.LockSupport

/** Identity owner that forgets a physical socket only after its exact close succeeds. */
internal class StandardSourceRetryableSockets {
    private enum class State { Owned, Closing }
    private val lock = Any()
    private val values = java.util.IdentityHashMap<Socket, State>()

    fun own(value: Socket) = synchronized(lock) {
        check(values.put(value, State.Owned) == null) { "socket already owned" }
    }

    fun closeExact(value: Socket?): Boolean {
        value ?: return true
        val claimed = synchronized(lock) {
            when (values[value]) {
                null -> false
                State.Closing -> return false
                State.Owned -> { values[value] = State.Closing; true }
            }
        }
        if (!claimed) return true
        val closed = runCatching(value::close).isSuccess
        synchronized(lock) {
            if (closed) values.remove(value) else values[value] = State.Owned
        }
        return closed
    }

    fun closeAndReport(): Boolean {
        val snapshot = synchronized(lock) { values.keys.toList() }
        var clean = true
        snapshot.forEach { if (!closeExact(it)) clean = false }
        return clean && synchronized(lock) { values.isEmpty() }
    }

    fun quarantineUntilDrained() {
        while (!closeAndReport()) {
            Thread.interrupted()
            LockSupport.parkNanos(TimeUnit.MILLISECONDS.toNanos(10))
        }
    }

    fun isEmpty(): Boolean = synchronized(lock) { values.isEmpty() }
}
