package com.superconnect.receiver

import java.net.InetSocketAddress
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread

internal interface StandardSourceDialTransport : AutoCloseable {
    var onConnected: (() -> Unit)?
    var onBytes: ((ByteArray) -> Unit)?
    var onClosed: (() -> Unit)?
    var onFailure: ((String) -> Unit)?
    fun connect(endpoint: StandardSourceEndpoint)
    fun trySend(bytes: ByteArray): Boolean
    fun trySendPriority(bytes: ByteArray): Boolean = trySend(bytes)
    fun trySendControl(payload: ByteArray, followingVideo: ByteArray?, frame: StandardSourceFrameEncoder): Boolean =
        withSourceControlFrame(payload, followingVideo, frame, ::trySend)
    fun trySendPriorityControl(payload: ByteArray, frame: StandardSourceFrameEncoder): Boolean =
        withSourceControlFrame(payload, null, frame, ::trySendPriority)
    fun connectionBindingSha256(): String? = null
    fun closeAndDrain(timeoutMs: Long): Boolean { close(); return true }
}

/** One-shot TCP dialer with one read owner and serialized whole-frame writes. */
internal class StandardTcpDialTransport(
    private val connectTimeoutMs: Int = 5_000,
    private val socketFactory: () -> Socket = ::Socket,
    private val resolver: StandardSourceAddressResolver = BlockingStandardSourceAddressResolver { endpoint ->
        InetAddress.getAllByName(endpoint.host).toList()
    },
    private val routeIsCurrent: () -> Boolean = { true },
    private val routeAuthority: StandardSourceRouteAuthority = StandardSourceRouteAuthority(routeIsCurrent),
    private val routeUseHook: (String) -> Unit = {},
    private val priorityThreadStarter: (Thread) -> Unit = Thread::start,
    private val log: (String) -> Unit = {},
) : StandardSourceDialTransport {
    override var onConnected: (() -> Unit)? = null
    override var onBytes: ((ByteArray) -> Unit)? = null
    override var onClosed: (() -> Unit)? = null
    override var onFailure: ((String) -> Unit)? = null

    private val started = AtomicBoolean(false)
    private val terminal = AtomicBoolean(false)
    private val lifecycleLock = Any()
    private val writeLock = Any()
    private val candidateSocket = AtomicReference<Socket?>(null)
    private val sockets = StandardSourceRetryableSockets()
    private val worker = AtomicReference<Thread?>(null)
    private val priorityWriter = AtomicReference<Thread?>(null)
    private val resolution = AtomicReference<StandardSourceAddressResolution?>(null)
    private val resolutionLock = Any()
    private val resolved = AtomicReference<Result<List<InetAddress>>?>(null)
    @Volatile private var connected = false

    init {
        require(connectTimeoutMs in 1..60_000) { "invalid TCP connect timeout" }
        routeAuthority.onRevoked {
            synchronized(resolutionLock) { resolution.get() }?.cancel()
            settleFailure(routeFailure("by platform invalidation"))
        }
    }

    override fun connect(endpoint: StandardSourceEndpoint) {
        check(started.compareAndSet(false, true)) { "Standard source dial transport is one-shot" }
        val createdWorker = thread(name = "sc-standard-source-dial", isDaemon = true, start = false) {
            var candidate: Socket? = null
            val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(connectTimeoutMs.toLong())
            fun remainingMs(): Long = TimeUnit.NANOSECONDS.toMillis(
                (deadline - System.nanoTime()).coerceAtLeast(0),
            ).coerceAtLeast(1)
            val acquisitionLease = routeAuthority.claim()
            if (acquisitionLease == null) {
                settleFailure(routeFailure("before dial acquisition"))
                worker.compareAndSet(Thread.currentThread(), null)
                return@thread
            }
            try {
                val signal = java.util.concurrent.CountDownLatch(1)
                routeUseHook("resolver-create")
                val activeResolution = synchronized(resolutionLock) {
                    resolver.resolve(endpoint) { result ->
                        resolved.set(result)
                        signal.countDown()
                    }.also { created ->
                        check(resolution.compareAndSet(null, created))
                        if (terminal.get()) created.cancel()
                    }
                }
                if (!signal.await(remainingMs(), TimeUnit.MILLISECONDS)) {
                    activeResolution.cancel()
                    error("source target DNS timed out")
                }
                check(activeResolution.drain(remainingMs())) {
                    "source target DNS worker did not drain"
                }
                resolution.compareAndSet(activeResolution, null)
                val addresses = checkNotNull(resolved.getAndSet(null)).getOrThrow()
                var lastFailure: Exception? = null
                for (address in addresses) {
                    if (terminal.get() || System.nanoTime() >= deadline) break
                    check(routeAuthority.isCurrent()) { "captured dial route changed before connect" }
                    routeUseHook("socket-create")
                    val created = socketFactory()
                    sockets.own(created)
                    candidate = created
                    if (!publishCandidate(created)) {
                        closeOwned(created)
                        return@thread
                    }
                    try {
                        created.tcpNoDelay = true
                        routeUseHook("connect")
                        created.connect(InetSocketAddress(address, endpoint.port),
                            remainingMs().coerceAtMost(Int.MAX_VALUE.toLong()).toInt())
                        check(routeAuthority.isCurrent()) { "captured dial route changed during connect" }
                        lastFailure = null
                        break
                    } catch (error: Exception) {
                        if (!routeAuthority.isCurrent()) throw error
                        lastFailure = error
                        if (!closeOwned(created)) {
                            throw IllegalStateException("failed candidate socket did not close", error)
                        }
                        candidate = null
                    }
                }
                if (candidate == null) throw lastFailure
                    ?: IllegalStateException("source target resolved no reachable addresses")
                val created = checkNotNull(candidate)
                val mayRead = synchronized(lifecycleLock) {
                    if (terminal.get() || candidateSocket.get() !== created) {
                        false
                    } else {
                        connected = true
                        true
                    }
                }
                if (!mayRead) return@thread
                val connectedLease = routeAuthority.claim()
                    ?: return@thread settleFailure(routeFailure("before connected callback"))
                val connectedDelivery = connectedLease.use {
                    routeUseHook("connected-callback")
                    val delivery = synchronized(lifecycleLock) {
                        val allowed = !terminal.get() && connected &&
                            candidateSocket.get() === created
                        allowed to onConnected.takeIf { allowed }
                    }
                    routeUseHook("connected-commit")
                    val committed = it.commitIfCurrent(delivery)
                    if (committed is StandardSourceRouteUse.Completed) {
                        committed.value.second?.invoke()
                        StandardSourceRouteUse.Completed(committed.value.first)
                    } else StandardSourceRouteUse.Revoked
                }
                if (connectedDelivery !is StandardSourceRouteUse.Completed ||
                    !connectedDelivery.value) {
                    if (connectedDelivery is StandardSourceRouteUse.Revoked) {
                        settleFailure(routeFailure("during connected callback"))
                    }
                    return@thread
                }
                if (terminal.get() || candidateSocket.get() !== created) return@thread
                val input = created.getInputStream()
                val buffer = ByteArray(64 * 1024)
                while (!terminal.get()) {
                    val count = input.read(buffer)
                    if (count < 0) break
                    if (count > 0) {
                        val lease = routeAuthority.claim()
                            ?: return@thread settleFailure(routeFailure("before read delivery"))
                        val delivery = lease.use {
                            routeUseHook("read-delivery")
                            val bytes = buffer.copyOf(count)
                            val callbackDelivery = synchronized(lifecycleLock) {
                                val allowed = !terminal.get() && connected &&
                                    candidateSocket.get() === created
                                allowed to onBytes.takeIf { allowed }
                            }
                            routeUseHook("read-commit")
                            val committed = it.commitIfCurrent(callbackDelivery)
                            if (committed is StandardSourceRouteUse.Completed) {
                                committed.value.second?.invoke(bytes)
                                StandardSourceRouteUse.Completed(committed.value.first)
                            } else StandardSourceRouteUse.Revoked
                        }
                        if (delivery !is StandardSourceRouteUse.Completed) {
                            settleFailure(routeFailure("during read delivery"))
                            break
                        }
                        if (!delivery.value && terminal.get()) break
                    }
                }
                settleClosed()
            } catch (error: Exception) {
                if (!terminal.get()) settleFailure(error.message ?: error.javaClass.simpleName)
            } finally {
                synchronized(resolutionLock) { resolution.get() }?.let { unresolved ->
                    runCatching(unresolved::cancel)
                    while (!runCatching { unresolved.drain(1_000) }.getOrDefault(false)) {
                        Thread.interrupted()
                    }
                    resolution.compareAndSet(unresolved, null)
                }
                candidate?.let { created ->
                    closeOwned(created)
                }
                sockets.quarantineUntilDrained()
                candidate?.let(::closeOwned)
                acquisitionLease.close()
                worker.compareAndSet(Thread.currentThread(), null)
            }
        }
        check(worker.compareAndSet(null, createdWorker)) { "Standard source dial worker already active" }
        runCatching { createdWorker.start() }.onFailure { error ->
            worker.compareAndSet(createdWorker, null)
            settleFailure(error.message ?: "dial worker could not start")
        }
    }

    override fun connectionBindingSha256(): String? {
        val lease = routeAuthority.claim() ?: run {
            settleFailure(routeFailure("before connection binding sample")); return null
        }
        return try {
            routeUseHook("binding-claimed")
            val candidate = candidateSocket.get() ?: return null
            val sampled = lease.runIfCurrent {
                routeUseHook("binding")
                val owned = synchronized(lifecycleLock) {
                    !terminal.get() && connected && candidateSocket.get() === candidate
                }
                if (owned) candidate.connectionBindingSha256() else null
            }
            if (sampled !is StandardSourceRouteUse.Completed) {
                settleFailure(routeFailure("during connection binding sample"))
                return null
            }
            routeUseHook("binding-commit")
            val result = lease.commitIfCurrent(sampled.value)
            when (result) {
                is StandardSourceRouteUse.Completed -> result.value
                StandardSourceRouteUse.Revoked -> {
                    settleFailure(routeFailure("during connection binding sample")); null
                }
            }
        } finally {
            lease.close()
        }
    }

    private fun publishCandidate(candidate: Socket): Boolean = synchronized(lifecycleLock) {
        !terminal.get() && candidateSocket.compareAndSet(null, candidate)
    }

    // Every CONTROL producer shares this physical write boundary, including the priority slot.
    // Acquire it before assigning a record sequence. Never wait for it on the heartbeat caller.
    private fun writeLocked(socket: Socket, bytes: ByteArray, frame: StandardSourceFrameEncoder?,
        followingVideo: ByteArray? = null) {
        val output = socket.getOutputStream()
        fun writeAndFlush(packet: ByteArray) {
            output.write(packet)
            output.flush()
        }
        if (frame == null) writeAndFlush(bytes)
        else withSourceControlFrame(bytes, followingVideo, frame, ::writeAndFlush)
    }

    override fun trySend(bytes: ByteArray): Boolean = sendRegular(bytes, null, null)
    override fun trySendControl(payload: ByteArray, followingVideo: ByteArray?, frame: StandardSourceFrameEncoder) =
        sendRegular(payload, followingVideo, frame)

    private fun sendRegular(bytes: ByteArray, followingVideo: ByteArray?, frame: StandardSourceFrameEncoder?): Boolean {
        if (bytes.isEmpty() || terminal.get() || !connected) return false
        val lease = routeAuthority.claim() ?: run {
            settleFailure(routeFailure("before write")); return false
        }
        return try {
            routeUseHook("write-claimed")
            val active = candidateSocket.get() ?: return false
            val written = lease.runIfCurrent {
                routeUseHook("write")
                synchronized(writeLock) {
                    if (terminal.get() || !connected || candidateSocket.get() !== active) false
                    else {
                        writeLocked(active, bytes, frame, followingVideo)
                        true
                    }
                }
            }
            if (written !is StandardSourceRouteUse.Completed) {
                settleFailure(routeFailure("during write"))
                return false
            }
            routeUseHook("write-commit")
            val result = lease.commitIfCurrent(written.value)
            when (result) {
                is StandardSourceRouteUse.Completed -> result.value
                StandardSourceRouteUse.Revoked -> {
                    settleFailure(routeFailure("during write")); false
                }
            }
        } catch (error: Exception) {
            log("Standard source TCP write failed: $error")
            settleFailure(error.message ?: error.javaClass.simpleName)
            false
        } finally {
            lease.close()
        }
    }

    /**
     * One reserved control lane; socket close bounds a write queued behind blocked media. This
     * method borrows [bytes] only until return. The worker owns an independent copy and overwrites
     * it after write/flush, route rejection, startup failure, or shutdown.
     */
    override fun trySendPriority(bytes: ByteArray): Boolean = sendPriority(bytes, null)
    override fun trySendPriorityControl(payload: ByteArray, frame: StandardSourceFrameEncoder) =
        sendPriority(payload, frame)

    private fun sendPriority(bytes: ByteArray, frame: StandardSourceFrameEncoder?): Boolean {
        if (bytes.isEmpty() || terminal.get() || !connected || priorityWriter.get() != null) {
            return false
        }
        val owned = bytes.copyOf()
        var transferred = false
        val lease = routeAuthority.claim() ?: run {
            owned.fill(0)
            settleFailure(routeFailure("before priority write")); return false
        }
        val active = try {
            routeUseHook("priority-claimed")
            candidateSocket.get()
        } catch (error: Throwable) {
            lease.close()
            owned.fill(0)
            settleFailure(error.message ?: "priority route authorization failed")
            return false
        } ?: run { lease.close(); owned.fill(0); return false }
        val writer = thread(name = "sc-standard-source-priority-write", isDaemon = true, start = false) {
            try {
                val result = lease.use {
                    routeUseHook("priority-write")
                    it.runIfCurrent {
                        synchronized(writeLock) {
                            if (!terminal.get() && connected && candidateSocket.get() === active) {
                                writeLocked(active, owned, frame)
                                true
                            } else false
                        }
                    }
                }
                if (result is StandardSourceRouteUse.Revoked) {
                    settleFailure(routeFailure("during priority write"))
                }
            } catch (error: Exception) {
                if (!terminal.get()) settleFailure(error.message ?: error.javaClass.simpleName)
            } finally {
                lease.close()
                owned.fill(0)
                priorityWriter.compareAndSet(Thread.currentThread(), null)
            }
        }
        if (!priorityWriter.compareAndSet(null, writer)) {
            lease.close()
            owned.fill(0)
            return false
        }
        return try {
            priorityThreadStarter(writer)
            transferred = true
            true
        } catch (error: Throwable) {
            // A test/custom starter may start the thread and then throw. Once it left NEW state the
            // worker is the sole owner; racing it with a caller-side wipe would corrupt the write.
            if (writer.state != Thread.State.NEW) {
                transferred = true
                true
            } else {
                lease.close()
                priorityWriter.compareAndSet(writer, null)
                settleFailure(error.message ?: "priority writer could not start")
                false
            }
        } finally {
            if (!transferred) owned.fill(0)
        }
    }

    private data class TerminalDelivery(
        val socket: Socket?,
        val callback: (() -> Unit)?,
    )

    /** Claims terminal state under internal locks; external callback runs only after they are released. */
    private fun claimFailure(message: String): TerminalDelivery? {
        if (!terminal.compareAndSet(false, true)) return null
        val owned = synchronized(lifecycleLock) {
            connected = false
            candidateSocket.get()
        }
        return TerminalDelivery(owned) { onFailure?.invoke(message) }
    }

    private fun deliver(delivery: TerminalDelivery?) {
        delivery ?: return
        closeOwned(delivery.socket)
        delivery.callback?.invoke()
    }

    private fun settleFailure(message: String) {
        deliver(claimFailure(message))
    }

    private fun requireCurrentRoute(stage: String): Boolean {
        if (routeAuthority.isCurrent()) return true
        settleFailure(routeFailure(stage))
        return false
    }

    private fun routeFailure(stage: String) = "captured dial route changed $stage"

    private fun settleClosed() {
        if (!terminal.compareAndSet(false, true)) return
        val owned = synchronized(lifecycleLock) {
            connected = false
            candidateSocket.get()
        }
        closeOwned(owned)
        onClosed?.invoke()
    }

    private fun closeOwned(candidate: Socket?): Boolean {
        val closed = sockets.closeExact(candidate)
        if (closed && candidate != null) synchronized(lifecycleLock) {
            if (candidateSocket.compareAndSet(candidate, null)) connected = false
        }
        return closed
    }

    internal fun hasPublishedCandidateForTesting(): Boolean = candidateSocket.get() != null

    override fun close() {
        settleClosed()
        routeAuthority.revoke()
    }

    override fun closeAndDrain(timeoutMs: Long): Boolean {
        require(timeoutMs >= 0) { "invalid dial drain timeout" }
        close()
        val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMs)
        fun remainingMs(): Long {
            val nanos = deadline - System.nanoTime()
            return if (nanos <= 0) 0 else
                TimeUnit.NANOSECONDS.toMillis(nanos).coerceAtLeast(1)
        }
        closeOwned(candidateSocket.get())
        sockets.closeAndReport()
        val activeResolution = synchronized(resolutionLock) { resolution.get() }
        activeResolution?.cancel()
        val resolutionDrained = activeResolution == null || remainingMs().let {
            it > 0 && activeResolution.drain(it)
        }
        if (resolutionDrained && activeResolution != null) {
            resolution.compareAndSet(activeResolution, null)
        }
        for (owned in listOfNotNull(worker.get(), priorityWriter.get()).distinct()) {
            if (owned === Thread.currentThread()) return false
            owned.interrupt()
            while (owned.isAlive) {
                val remaining = remainingMs()
                if (remaining <= 0) return false
                try { owned.join(remaining) } catch (_: InterruptedException) {
                    Thread.currentThread().interrupt()
                    return false
                }
            }
        }
        closeOwned(candidateSocket.get())
        val socketsDrained = sockets.closeAndReport()
        val routeDrained = remainingMs().let { remaining ->
            remaining >= 0 && routeAuthority.awaitDrained(remaining)
        }
        return socketsDrained && sockets.isEmpty() && candidateSocket.get() == null &&
            resolutionDrained && routeDrained && resolution.get() == null &&
            worker.get() == null && priorityWriter.get() == null
    }
}
