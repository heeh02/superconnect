package com.superconnect.receiver

import android.content.Intent
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicLong

internal enum class StandardProjectionPhase { Starting, Recovering, Streaming, Stopped, Failed }

internal data class StandardProjectionStatus(val phase: StandardProjectionPhase, val detail: String? = null) {
    val isTerminal: Boolean get() = phase == StandardProjectionPhase.Stopped ||
        phase == StandardProjectionPhase.Failed
}

internal fun interface StandardProjectionStatusObserver {
    fun onProjectionStatus(status: StandardProjectionStatus)
}

internal data class StandardProjectionRequest(
    val resultCode: Int,
    val permissionData: Intent,
    val recoveryOwner: StandardSourceConnectionRecoveryOwner,
)

internal data class StandardProjectionOwnedRequest(val id: Long, val request: StandardProjectionRequest)
internal fun interface StandardProjectionStopOwner { fun requestStop(reason: String) }

/** Same-process one-use handoff with weak UI observation and exactly one terminal status. */
internal object StandardProjectionHandoff {
    private data class Pending(val id: Long, val request: StandardProjectionRequest)
    private val lock = Any()
    private val next = AtomicLong(1)
    private var pending: Pending? = null
    private var activeId = 0L
    private var activeOwner: StandardSourceConnectionRecoveryOwner? = null
    private var activeService: StandardProjectionStopOwner? = null
    private var status: StandardProjectionStatus? = null
    private var observer = WeakReference<StandardProjectionStatusObserver>(null)

    fun publish(request: StandardProjectionRequest): Long {
        val id: Long
        val callback: StandardProjectionStatusObserver?
        val starting = StandardProjectionStatus(StandardProjectionPhase.Starting)
        var newlyClaimed = false
        synchronized(lock) {
            check(pending == null && activeId == 0L) { "projection handoff already active" }
            newlyClaimed = !StandardSourceRecoveryDrain.isCurrent(request.recoveryOwner)
            check(!newlyClaimed || StandardSourceRecoveryDrain.claim(request.recoveryOwner)) {
                "another Standard recovery owner is active or quarantined"
            }
            try {
                id = next.getAndUpdate { if (it == Long.MAX_VALUE) 1 else it + 1 }
                pending = Pending(id, request)
                status = starting
                callback = observer.get()
            } catch (error: Throwable) {
                if (newlyClaimed) StandardSourceRecoveryDrain.submit(request.recoveryOwner)
                throw error
            }
        }
        notify(callback, starting)
        return id
    }

    fun publishOrClose(request: StandardProjectionRequest): Long? =
        runCatching { publish(request) }.getOrElse {
            if (!holds(request.recoveryOwner)) {
                if (StandardSourceRecoveryDrain.isCurrent(request.recoveryOwner)) {
                    StandardSourceRecoveryDrain.submit(request.recoveryOwner)
                } else StandardSourceRecoveryDrain.discard(request.recoveryOwner)
            }
            null
        }

    fun consume(id: Long, service: StandardProjectionStopOwner): StandardProjectionOwnedRequest? =
        synchronized(lock) {
            val value = pending ?: return@synchronized null
            if (value.id != id) return@synchronized null
            pending = null
            activeId = id
            activeOwner = value.request.recoveryOwner
            activeService = service
            StandardProjectionOwnedRequest(id, value.request)
        }

    fun cancel(id: Long, detail: String) {
        val request: StandardProjectionRequest?
        val callback: StandardProjectionStatusObserver?
        synchronized(lock) {
            val value = pending
            if (value?.id != id) return
            pending = null
            request = value.request
            status = null
            callback = observer.get()
        }
        request?.recoveryOwner?.let(StandardSourceRecoveryDrain::submit)
        notify(callback, StandardProjectionStatus(StandardProjectionPhase.Stopped, detail))
    }

    fun failPending(id: Long, detail: String) {
        val request: StandardProjectionRequest?
        val callback: StandardProjectionStatusObserver?
        synchronized(lock) {
            val value = pending
            if (value?.id != id) return
            pending = null
            request = value.request
            status = null
            callback = observer.get()
        }
        request?.recoveryOwner?.let(StandardSourceRecoveryDrain::submit)
        notify(callback, StandardProjectionStatus(StandardProjectionPhase.Failed, detail))
    }

    fun update(id: Long, value: StandardProjectionStatus) {
        val callback: StandardProjectionStatusObserver?
        synchronized(lock) {
            if (activeId != id || status?.isTerminal == true) return
            callback = observer.get()
            if (value.isTerminal) {
                status = null
                activeId = 0
                activeOwner = null
                activeService = null
            } else status = value
        }
        notify(callback, value)
    }

    fun registerObserver(value: StandardProjectionStatusObserver): StandardProjectionStatus? =
        synchronized(lock) { observer = WeakReference(value); status }

    fun unregisterObserver(value: StandardProjectionStatusObserver) = synchronized(lock) {
        if (observer.get() === value) observer = WeakReference(null)
    }

    fun currentStatus(): StandardProjectionStatus? = synchronized(lock) { status }
    fun hasCurrent(): Boolean = synchronized(lock) { pending != null || activeId != 0L }
    private fun holds(owner: StandardSourceConnectionRecoveryOwner): Boolean = synchronized(lock) {
        pending?.request?.recoveryOwner === owner || activeOwner === owner
    }
    fun stopCurrent(reason: String) {
        val request: StandardProjectionRequest?
        val service: StandardProjectionStopOwner?
        val callback: StandardProjectionStatusObserver?
        synchronized(lock) {
            request = pending?.request
            if (request != null) {
                pending = null
                status = null
            }
            service = activeService
            callback = observer.get()
        }
        if (request != null) {
            StandardSourceRecoveryDrain.submit(request.recoveryOwner)
            notify(callback, StandardProjectionStatus(StandardProjectionPhase.Stopped, reason))
        } else service?.requestStop(reason)
    }

    private fun notify(observer: StandardProjectionStatusObserver?, value: StandardProjectionStatus) {
        runCatching { observer?.onProjectionStatus(value) }
    }
}
