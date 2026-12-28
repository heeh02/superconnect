package com.superconnect.receiver

import android.content.Intent
import java.lang.ref.WeakReference
import java.util.concurrent.atomic.AtomicLong

internal enum class StandardProjectionPhase { Starting, Recovering, Streaming, Stopping, Stopped, Failed }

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

    fun cancel(id: Long, detail: String) =
        stop(detail, pendingId = id)

    fun failPending(id: Long, detail: String) =
        stop(detail, pendingId = id, failure = true)

    fun update(id: Long, value: StandardProjectionStatus) {
        val callback: StandardProjectionStatusObserver?
        synchronized(lock) {
            if (id == 0L || activeId != id) return
            if (status?.phase == StandardProjectionPhase.Stopping && !value.isTerminal) return
            status = value
            callback = observer.get()
            if (value.isTerminal) {
                activeId = 0
                activeOwner = null
                activeService = null
            }
        }
        notify(callback, value)
    }

    fun registerObserver(value: StandardProjectionStatusObserver): StandardProjectionStatus? =
        synchronized(lock) { observer = WeakReference(value); status?.takeUnless { it.isTerminal } }

    fun unregisterObserver(value: StandardProjectionStatusObserver) = synchronized(lock) {
        if (observer.get() === value) observer = WeakReference(null)
    }

    fun currentStatus(): StandardProjectionStatus? = synchronized(lock) { status?.takeUnless { it.isTerminal } }

    /** Called when the posted UI callback runs. An equal phase from another owner is stale. */
    fun accepts(observer: StandardProjectionStatusObserver, event: StandardProjectionStatus): Boolean =
        synchronized(lock) { this.observer.get() === observer && status === event }

    fun hasCurrent(): Boolean = synchronized(lock) { pending != null || activeId != 0L }
    private fun holds(owner: StandardSourceConnectionRecoveryOwner): Boolean = synchronized(lock) {
        pending?.request?.recoveryOwner === owner || activeOwner === owner
    }

    fun stopCurrent(reason: String) = stop(reason)

    private fun stop(reason: String, pendingId: Long? = null, failure: Boolean = false) {
        val request: StandardProjectionRequest?
        val service: StandardProjectionStopOwner?
        val callback: StandardProjectionStatusObserver?
        val stopping = StandardProjectionStatus(StandardProjectionPhase.Stopping)
        synchronized(lock) {
            if (pendingId != null && pending?.id != pendingId) return
            request = pending?.request
            service = activeService
            if (request == null && service == null) return
            if (status?.phase == StandardProjectionPhase.Stopping) return
            pending = null
            status = stopping
            callback = observer.get()
        }
        notify(callback, stopping)
        if (request != null) {
            val terminal = if (failure) StandardProjectionPhase.Failed else StandardProjectionPhase.Stopped
            drainBeforeService(request.recoveryOwner, stopping, StandardProjectionStatus(terminal, reason))
        } else service?.requestStop(reason)
    }

    /** A disconnected Activity or cancelled consent prompt has no FGS resources to drain. */
    fun stopBeforeService(owner: StandardSourceConnectionRecoveryOwner) {
        val stopping = StandardProjectionStatus(StandardProjectionPhase.Stopping)
        val callback = synchronized(lock) {
            if (pending != null || activeId != 0L || !StandardSourceRecoveryDrain.isCurrent(owner)) return
            status = stopping
            observer.get()
        }
        notify(callback, stopping)
        drainBeforeService(owner, stopping, StandardProjectionStatus(StandardProjectionPhase.Stopped))
    }

    private fun drainBeforeService(
        owner: StandardSourceConnectionRecoveryOwner,
        stopping: StandardProjectionStatus,
        result: StandardProjectionStatus,
    ) {
        StandardSourceRecoveryDrain.submit(owner) { drained ->
            if (!drained) return@submit
            val callback = synchronized(lock) {
                // The slot may have been reused between releasing the lease and this callback.
                if (status !== stopping) return@submit
                status = result
                observer.get()
            }
            notify(callback, result)
        }
    }

    private fun notify(observer: StandardProjectionStatusObserver?, value: StandardProjectionStatus) {
        runCatching { observer?.onProjectionStatus(value) }
    }
}
