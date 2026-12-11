package com.superconnect.receiver

import java.io.ByteArrayOutputStream
import java.io.InputStream
import java.io.OutputStream
import java.net.Socket
import java.net.SocketAddress
import java.net.SocketException
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicBoolean

private const val WAIT_SECONDS = 2L
private val endpoint = StandardSourceEndpoint("127.0.0.1", 9)

private fun waitUntil(condition: () -> Boolean) {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS)
    while (!condition()) {
        check(System.nanoTime() < deadline) { "condition did not become true" }
        Thread.yield()
    }
}

private open class TrackedSocket : Socket() {
    val closeCalls = AtomicInteger(0)
    val closed = CountDownLatch(1)

    override fun close() {
        closeCalls.incrementAndGet()
        closed.countDown()
        super.close()
    }
}

private class BlockingConnectSocket : TrackedSocket() {
    val connectEntered = CountDownLatch(1)
    val connectExited = CountDownLatch(1)

    override fun connect(endpoint: SocketAddress?, timeout: Int) {
        connectEntered.countDown()
        check(closed.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "blocking connect was not released by Socket.close"
        }
        connectExited.countDown()
        throw SocketException("closed while connecting")
    }
}

private class FailingConnectSocket : TrackedSocket() {
    override fun connect(endpoint: SocketAddress?, timeout: Int) {
        throw SocketException("synthetic connect failure")
    }
}

private class ThrowOnceCloseSocket(
    private val failConnect: Boolean = false,
    private val eofImmediately: Boolean = false,
) : Socket() {
    val closeCalls = AtomicInteger(0)
    val successfulCloses = AtomicInteger(0)
    val connected = CountDownLatch(1)
    val readEntered = CountDownLatch(1)
    private val physicallyClosed = CountDownLatch(1)
    private val input = object : InputStream() {
        override fun read(): Int = error("bulk read required")
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            readEntered.countDown()
            if (!eofImmediately) physicallyClosed.await()
            return -1
        }
    }
    private val output = ByteArrayOutputStream()

    override fun connect(endpoint: SocketAddress?, timeout: Int) {
        connected.countDown()
        if (failConnect) throw SocketException("synthetic connect failure")
    }
    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): OutputStream = output
    override fun close() {
        if (closeCalls.incrementAndGet() == 1) {
            throw SocketException("synthetic first close failure")
        }
        successfulCloses.incrementAndGet()
        physicallyClosed.countDown()
        super.close()
    }
}

private class ControlledCloseSocket(
    private val failConnect: Boolean = false,
    private val eofImmediately: Boolean = false,
    failuresBeforeSuccess: Int? = null,
    private val pauseSuccessfulClose: Boolean = false,
) : Socket() {
    val closeCalls = AtomicInteger(0)
    val successfulCloses = AtomicInteger(0)
    val maxConcurrentCloses = AtomicInteger(0)
    val connected = CountDownLatch(1)
    val readEntered = CountDownLatch(1)
    val successfulCloseEntered = CountDownLatch(1)
    val releaseSuccessfulClose = CountDownLatch(if (pauseSuccessfulClose) 1 else 0)
    private val activeCloses = AtomicInteger(0)
    private val remainingFailures = AtomicInteger(failuresBeforeSuccess ?: Int.MAX_VALUE)
    private val successAllowed = AtomicBoolean(failuresBeforeSuccess != null)
    private val physicallyClosed = CountDownLatch(1)
    private val input = object : InputStream() {
        override fun read(): Int = error("bulk read required")
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            readEntered.countDown()
            if (!eofImmediately) physicallyClosed.await()
            return -1
        }
    }
    private val output = ByteArrayOutputStream()

    fun allowPhysicalClose() { successAllowed.set(true); remainingFailures.set(0) }

    override fun connect(endpoint: SocketAddress?, timeout: Int) {
        connected.countDown()
        if (failConnect) throw SocketException("synthetic connect failure")
    }
    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): OutputStream = output
    override fun close() {
        val concurrent = activeCloses.incrementAndGet()
        maxConcurrentCloses.updateAndGet { maxOf(it, concurrent) }
        try {
            closeCalls.incrementAndGet()
            if (!successAllowed.get() || remainingFailures.getAndUpdate { maxOf(0, it - 1) } > 0) {
                throw SocketException("synthetic retained close failure")
            }
            successfulCloseEntered.countDown()
            check(releaseSuccessfulClose.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
                "successful physical close was not released"
            }
            successfulCloses.incrementAndGet()
            physicallyClosed.countDown()
            super.close()
        } finally {
            activeCloses.decrementAndGet()
        }
    }
}

private class SuccessfulEofSocket : TrackedSocket() {
    val connectEntered = CountDownLatch(1)
    val releaseEof = CountDownLatch(1)
    private val input = object : InputStream() {
        override fun read(): Int {
            check(releaseEof.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "EOF was not released" }
            return -1
        }

        override fun read(bytes: ByteArray, offset: Int, length: Int): Int = read()
    }
    private val output = ByteArrayOutputStream()

    override fun connect(endpoint: SocketAddress?, timeout: Int) {
        connectEntered.countDown()
    }

    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): ByteArrayOutputStream = output

    override fun close() {
        releaseEof.countDown()
        super.close()
    }
}

private class OneChunkSocket : TrackedSocket() {
    val connected = CountDownLatch(1)
    private var delivered = false
    private val input = object : InputStream() {
        override fun read(): Int = error("bulk read required")
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            if (!delivered) {
                delivered = true
                bytes[offset] = 7
                return 1
            }
            check(closed.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "socket close was not observed" }
            return -1
        }
    }
    private val output = ByteArrayOutputStream()

    override fun connect(endpoint: SocketAddress?, timeout: Int) { connected.countDown() }
    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): ByteArrayOutputStream = output
}

private class BlockingOutputSocket : TrackedSocket() {
    val writeEntered = CountDownLatch(1)
    private val input = object : InputStream() {
        override fun read(): Int { closed.await(); return -1 }
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int = read()
    }
    private val output = object : OutputStream() {
        override fun write(value: Int) = write(byteArrayOf(value.toByte()))
        override fun write(bytes: ByteArray, offset: Int, length: Int) {
            writeEntered.countDown()
            closed.await()
            throw SocketException("closed blocked write")
        }
    }
    override fun connect(endpoint: SocketAddress?, timeout: Int) = Unit
    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): OutputStream = output
}

/** A connected socket whose first inbound byte is released after the captured route is revoked. */
private class PostConnectRouteSocket : TrackedSocket() {
    val connected = CountDownLatch(1)
    val readEntered = CountDownLatch(1)
    val releaseRead = CountDownLatch(1)
    val writes = AtomicInteger(0)
    private var delivered = false
    private val input = object : InputStream() {
        override fun read(): Int = error("bulk read required")
        override fun read(bytes: ByteArray, offset: Int, length: Int): Int {
            if (!delivered) {
                readEntered.countDown()
                check(releaseRead.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
                    "route-fence read was not released"
                }
                delivered = true
                bytes[offset] = 11
                return 1
            }
            closed.await()
            return -1
        }
    }
    private val output = object : OutputStream() {
        override fun write(value: Int) = write(byteArrayOf(value.toByte()))
        override fun write(bytes: ByteArray, offset: Int, length: Int) {
            writes.incrementAndGet()
        }
    }

    override fun connect(endpoint: SocketAddress?, timeout: Int) { connected.countDown() }
    override fun getInputStream(): InputStream = input
    override fun getOutputStream(): OutputStream = output
    override fun isConnected(): Boolean = true
    override fun getLocalSocketAddress(): SocketAddress =
        java.net.InetSocketAddress("127.0.0.1", 41_001)
    override fun getRemoteSocketAddress(): SocketAddress =
        java.net.InetSocketAddress("127.0.0.1", 41_002)
    override fun close() {
        releaseRead.countDown()
        super.close()
    }
}

private class CallbackTrace(transport: StandardTcpDialTransport) {
    val connected = AtomicInteger(0)
    val bytes = AtomicInteger(0)
    val closed = AtomicInteger(0)
    val failed = AtomicInteger(0)
    val closedSignal = CountDownLatch(1)
    val failedSignal = CountDownLatch(1)
    val connectedSignal = CountDownLatch(1)

    init {
        transport.onConnected = {
            connected.incrementAndGet()
            connectedSignal.countDown()
        }
        transport.onBytes = { bytes.incrementAndGet() }
        transport.onClosed = {
            closed.incrementAndGet()
            closedSignal.countDown()
        }
        transport.onFailure = {
            failed.incrementAndGet()
            failedSignal.countDown()
        }
    }

    fun checkOnlyClosed() {
        check(connected.get() == 0) { "close raced into onConnected" }
        check(bytes.get() == 0) { "close raced into onBytes" }
        check(failed.get() == 0) { "explicit close raced into onFailure" }
        check(closed.get() == 1) { "explicit close must notify exactly once" }
    }
}

private fun awaitNoDialThread() {
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS)
    do {
        val live = Thread.getAllStackTraces().keys.any {
            it.isAlive && it.name in setOf(
                "sc-standard-source-dial", "sc-standard-source-resolver",
                "sc-standard-source-priority-write",
            )
        }
        if (!live) return
        Thread.sleep(10)
    } while (System.nanoTime() < deadline)
    error("STANDARD source dial thread accumulated after terminal transition")
}

private fun resolverIgnoringInterruptStaysOwnedAndBounded() {
    val entered = CountDownLatch(1)
    val release = CountDownLatch(1)
    val transport = StandardTcpDialTransport(resolver = BlockingStandardSourceAddressResolver {
        entered.countDown()
        while (true) try { release.await(); break } catch (_: InterruptedException) { Unit }
        listOf(java.net.InetAddress.getLoopbackAddress())
    })
    transport.connect(endpoint)
    check(entered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(!transport.closeAndDrain(50)) { "interrupt-ignoring DNS reported drained" }
    repeat(3) {
        check(!transport.closeAndDrain(25))
        check(Thread.getAllStackTraces().keys.count {
            it.isAlive && it.name == "sc-standard-source-resolver"
        } == 1) { "retries accumulated resolver workers" }
    }
    release.countDown()
    check(transport.closeAndDrain(1_000)) { "released DNS quarantine did not drain" }
    awaitNoDialThread()
}

private fun priorityThreadStartFailureTerminatesTransport() {
    val socket = SuccessfulEofSocket()
    val transport = StandardTcpDialTransport(
        socketFactory = { socket },
        priorityThreadStarter = { error("synthetic thread start failure") },
    )
    val trace = CallbackTrace(transport)
    transport.connect(endpoint)
    check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(!transport.trySendPriority(byteArrayOf(1)))
    check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
        "priority writer start failure disabled heartbeat without terminal"
    }
    check(transport.closeAndDrain(1_000))
    awaitNoDialThread()
}

private fun routeSwapAfterConnectCannotPublishReadyTransport() {
    val current = AtomicBoolean(true)
    val socket = object : TrackedSocket() {
        override fun connect(endpoint: SocketAddress?, timeout: Int) { current.set(false) }
    }
    val transport = StandardTcpDialTransport(
        socketFactory = { socket },
        routeIsCurrent = current::get,
    )
    val trace = CallbackTrace(transport)
    transport.connect(endpoint)
    check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(trace.connected.get() == 0) { "stale captured route published onConnected" }
    check(transport.closeAndDrain(1_000))
    awaitNoDialThread()
}

private fun postConnectRouteSwapFencesEveryIoAndEvidencePath() {
    fun connectedTransport(): Triple<StandardTcpDialTransport, PostConnectRouteSocket, CallbackTrace> {
        val current = AtomicBoolean(true)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket },
            routeIsCurrent = current::get,
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        current.set(false)
        return Triple(transport, socket, trace)
    }
    fun assertOneRouteFailure(
        transport: StandardTcpDialTransport,
        socket: PostConnectRouteSocket,
        trace: CallbackTrace,
    ) {
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "revoked captured route did not terminate the connected transport"
        }
        check(socket.closed.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "revoked captured route retained its exact Network socket"
        }
        check(trace.connected.get() == 1 && trace.failed.get() == 1 &&
            trace.closed.get() == 0 && trace.bytes.get() == 0) {
            "route revocation did not publish exactly one failure and suppress stale bytes"
        }
        check(socket.closeCalls.get() == 1) { "route-revoked socket was not closed exactly once" }
        check(transport.closeAndDrain(1_000))
    }

    run {
        val (transport, socket, trace) = connectedTransport()
        check(!transport.trySend(byteArrayOf(1))) { "ordinary write used a revoked route" }
        check(socket.writes.get() == 0)
        assertOneRouteFailure(transport, socket, trace)
    }
    run {
        val (transport, socket, trace) = connectedTransport()
        check(!transport.trySendPriority(byteArrayOf(2))) { "priority write used a revoked route" }
        check(socket.writes.get() == 0)
        assertOneRouteFailure(transport, socket, trace)
    }
    run {
        val (transport, socket, trace) = connectedTransport()
        socket.releaseRead.countDown()
        assertOneRouteFailure(transport, socket, trace)
    }
    run {
        val (transport, socket, trace) = connectedTransport()
        check(transport.connectionBindingSha256() == null) {
            "evidence sampled a binding from a revoked route"
        }
        assertOneRouteFailure(transport, socket, trace)
    }
    awaitNoDialThread()
}

private fun routeRevocationWinsAfterClaimBeforePhysicalUse() {
    fun race(stage: String, action: (StandardTcpDialTransport) -> Unit) {
        val authority = StandardSourceRouteAuthority()
        val hookEntered = CountDownLatch(1)
        val releaseHook = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket },
            routeAuthority = authority,
            routeUseHook = { value -> if (value == stage) {
                hookEntered.countDown()
                check(releaseHook.await(WAIT_SECONDS, TimeUnit.SECONDS))
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        val finished = CountDownLatch(1)
        Thread({ action(transport); finished.countDown() }, "route-claim-$stage").apply {
            isDaemon = true; start()
        }
        check(hookEntered.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "$stage did not claim a lease" }
        authority.revoke()
        releaseHook.countDown()
        check(finished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.writes.get() == 0 && trace.bytes.get() == 0) {
            "$stage touched a stale route after its lease was revoked"
        }
        check(transport.closeAndDrain(1_000))
    }
    race("write") { check(!it.trySend(byteArrayOf(1))) }
    race("binding-commit") { check(it.connectionBindingSha256() == null) }

    run {
        val authority = StandardSourceRouteAuthority()
        val hookEntered = CountDownLatch(1); val releaseHook = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket }, routeAuthority = authority,
            routeUseHook = { if (it == "priority-write") {
                hookEntered.countDown(); releaseHook.await()
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.trySendPriority(byteArrayOf(7)))
        check(hookEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        authority.revoke(); releaseHook.countDown()
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.writes.get() == 0) {
            "priority writer touched a stale route after its lease was revoked"
        }
        check(transport.closeAndDrain(1_000) && authority.awaitDrained(1_000))
    }

    val authority = StandardSourceRouteAuthority()
    val deliveryEntered = CountDownLatch(1); val releaseDelivery = CountDownLatch(1)
    val socket = PostConnectRouteSocket()
    val transport = StandardTcpDialTransport(
        socketFactory = { socket }, routeAuthority = authority,
        routeUseHook = { if (it == "read-commit") {
            deliveryEntered.countDown(); releaseDelivery.await()
        } },
    )
    val trace = CallbackTrace(transport)
    transport.connect(endpoint)
    check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    socket.releaseRead.countDown()
    check(deliveryEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    authority.revoke(); releaseDelivery.countDown()
    check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(trace.bytes.get() == 0) { "read callback escaped after route lease revocation" }
    check(transport.closeAndDrain(1_000))
    check(authority.awaitDrained(1_000))
    awaitNoDialThread()
}

private fun routeRevocationOwnsFinalCallbackAndSuccessCommit() {
    run {
        val authority = StandardSourceRouteAuthority()
        val commitEntered = CountDownLatch(1); val releaseCommit = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket }, routeAuthority = authority,
            routeUseHook = { if (it == "connected-commit") {
                commitEntered.countDown(); releaseCommit.await()
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(commitEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        authority.revoke(); releaseCommit.countDown()
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(trace.connected.get() == 0) {
            "onConnected started after its route authority was revoked"
        }
        check(transport.closeAndDrain(1_000))
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val commitEntered = CountDownLatch(1); val releaseCommit = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket }, routeAuthority = authority,
            routeUseHook = { if (it == "write-commit") {
                commitEntered.countDown(); releaseCommit.await()
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        var result: Boolean? = null
        val finished = CountDownLatch(1)
        Thread({ result = transport.trySend(byteArrayOf(1)); finished.countDown() },
            "route-write-final-commit").apply { isDaemon = true; start() }
        check(commitEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        authority.revoke(); releaseCommit.countDown()
        check(finished.await(WAIT_SECONDS, TimeUnit.SECONDS) && result == false)
        check(socket.writes.get() == 1) {
            "fixture did not cross the post-I/O/pre-success route window"
        }
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.closeAndDrain(1_000))
    }
    awaitNoDialThread()
}

private fun claimedRouteLeasesCannotLeakOnEarlyExitOrPriorityRace() {
    run {
        val authority = StandardSourceRouteAuthority()
        val claimed = CountDownLatch(1); val release = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket }, routeAuthority = authority,
            routeUseHook = { if (it == "write-claimed") {
                claimed.countDown(); release.await()
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        val finished = CountDownLatch(1)
        Thread({ transport.trySend(byteArrayOf(1)); finished.countDown() },
            "route-claim-early-exit").apply { isDaemon = true; start() }
        check(claimed.await(WAIT_SECONDS, TimeUnit.SECONDS))
        transport.close(); release.countDown()
        check(finished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.closeAndDrain(1_000) && authority.awaitDrained(1_000))
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val writerEntered = CountDownLatch(1)
        val loserReturned = CountDownLatch(1)
        val release = CountDownLatch(1)
        val socket = PostConnectRouteSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket }, routeAuthority = authority,
            routeUseHook = { if (it == "priority-write") {
                writerEntered.countDown(); release.await()
            } },
        )
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        val results = java.util.concurrent.CopyOnWriteArrayList<Boolean>()
        val done = CountDownLatch(2)
        try {
            repeat(2) { index -> Thread({
                val result = transport.trySendPriority(byteArrayOf(index.toByte()))
                results += result
                if (!result) loserReturned.countDown()
                done.countDown()
            }, "route-priority-contender-$index").apply { isDaemon = true; start() } }
            check(writerEntered.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
                "priority winner did not hold its registered writer slot"
            }
            check(loserReturned.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
                "priority loser did not return while the winner held its writer slot"
            }
            release.countDown()
            check(done.await(WAIT_SECONDS, TimeUnit.SECONDS))
            check(transport.closeAndDrain(1_000) && authority.awaitDrained(1_000))
            check(results.count { it } == 1) { "priority CAS admitted multiple writers: $results" }
        } finally {
            release.countDown()
            transport.close()
            transport.closeAndDrain(1_000)
        }
    }
    awaitNoDialThread()
}

private fun platformCallbackEpochAndRouteRegistryNeverReviveStaleFacts() {
    val epoch = StandardSourcePlatformCallbackEpoch<Long>()
    epoch.start()
    val old = checkNotNull(epoch.begin(7, currentExists = true, allowCreate = false))
    epoch.supersede(7)
    check(!epoch.accepts(old)) { "onLost allowed older link-properties facts to revive a route" }
    val closeRace = checkNotNull(epoch.begin(7, currentExists = true, allowCreate = false))
    epoch.close()
    check(!epoch.accepts(closeRace)) { "platform close allowed an in-flight callback to commit" }
    epoch.start()
    check(!epoch.accepts(old)) { "new registration lifecycle accepted an old callback ticket" }

    val registry = StandardSourceRouteAuthorityRegistry()
    val high = StandardSourceRouteSnapshot(StandardSourceDialRouteKind.Preferred, 20, "wifi-high")
    val low = StandardSourceRouteSnapshot(StandardSourceDialRouteKind.Preferred, 10, "wifi-low")
    val firstHigh = registry.issue(high)
    registry.retireStale(low, null, null).forEach(StandardSourceRouteAuthority::revoke)
    check(!firstHigh.isCurrent()) { "lower-handle route selection did not revoke old authority" }
    val selectedLow = registry.issue(low)
    registry.retireStale(high, null, null).forEach(StandardSourceRouteAuthority::revoke)
    check(!selectedLow.isCurrent()) { "loss of selected route retained its old authority" }
    val secondHigh = registry.issue(high)
    check(secondHigh !== firstHigh && secondHigh.isCurrent() && !firstHigh.isCurrent()) {
        "returning candidate revived a previously revoked route authority"
    }
    registry.closeClaims().forEach(StandardSourceRouteAuthority::revoke)
}

private fun routeDrainSerializesPublicationAndKeepsStickyFailures() {
    val delivered = java.util.concurrent.CopyOnWriteArrayList<StandardSourcePathObservation>()
    val terminal = AtomicInteger(0)
    val owner = StandardSourceRouteDrainOwner(timeoutMs = 50, terminal = terminal::incrementAndGet)
    var epoch = 1L
    val noLease = StandardSourceRouteAuthority().also(StandardSourceRouteAuthority::revoke)
    val changed = StandardSourcePathObservation(1, "wifi-a", null, null)
    owner.publish(owner.reserve(listOf(noLease)), changed, delivered::add) { epoch == 1L }
    owner.retire(owner.reserve(emptyList())) // A no-op must not supersede pending publication.
    val deadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS)
    while (delivered.isEmpty() && System.nanoTime() < deadline) Thread.sleep(5)
    check(delivered == listOf(changed)) { "no-op route event swallowed a pending path change" }

    val held = StandardSourceRouteAuthority()
    val lease = checkNotNull(held.claim())
    epoch = 2
    owner.retire(owner.reserve(listOf(held))) // Failure poisons later current publication.
    Thread.sleep(100)
    check(terminal.get() == 1) { "drain-only route failure was silently forgotten" }
    epoch = 3
    val next = StandardSourcePathObservation(2, "wifi-b", null, null)
    owner.publish(owner.reserve(emptyList()), next, delivered::add) { epoch == 3L }
    val terminalDeadline = System.nanoTime() + TimeUnit.SECONDS.toNanos(WAIT_SECONDS)
    while (delivered.lastOrNull()?.terminalReason == null &&
        System.nanoTime() < terminalDeadline) Thread.sleep(5)
    check(delivered.last().terminalReason == StandardSourcePathTerminalReason.RouteDrainFailed) {
        "failed stale route drain was forgotten by a later current path publication"
    }
    check(terminal.get() == 1) { "route drain terminal callback was not exactly once" }
    check(!owner.closeAndReport(emptyList(), 25)) {
        "route drain owner reported closed while an exact residual lease remained"
    }
    lease.close()
    check(owner.closeAndReport(emptyList(), 1_000)) {
        "route drain owner did not retry and release its retained residual authority"
    }

    val closeRaceOwner = StandardSourceRouteDrainOwner(timeoutMs = 50)
    val closeRaceAuthority = StandardSourceRouteAuthority()
    val closeRaceLease = checkNotNull(closeRaceAuthority.claim())
    val delayedDispatch = closeRaceOwner.reserve(listOf(closeRaceAuthority))
    check(!closeRaceAuthority.isCurrent() && closeRaceAuthority.claim() == null) {
        "reserved stale route accepted a post-mutation lease before delayed dispatch"
    }
    check(!closeRaceOwner.closeAndReport(emptyList(), 25)) {
        "close ignored a route reserved before mutation dispatch"
    }
    closeRaceOwner.retire(delayedDispatch) // Simulates dispatch resuming after close.
    closeRaceLease.close()
    check(closeRaceOwner.closeAndReport(emptyList(), 1_000)) {
        "late post-close dispatch lost the exact reserved route"
    }
}

private fun numericAddressesBypassDnsAndLegacyUsesOnlyCapturedNetworkResolver() {
    fun probe(host: String, sdk: Int): Pair<List<java.net.InetAddress>?, Pair<Int, Int>> {
        var modernCalls = 0; var legacyCalls = 0
        val modern = BlockingStandardSourceAddressResolver {
            modernCalls += 1; listOf(java.net.InetAddress.getLoopbackAddress())
        }
        val legacy = BlockingStandardSourceAddressResolver {
            legacyCalls += 1; listOf(java.net.InetAddress.getByAddress(byteArrayOf(10, 0, 0, 9)))
        }
        val resolver = StandardSourceNetworkAddressResolver(sdk, modern, legacy)
        var answer: List<java.net.InetAddress>? = null
        val complete = CountDownLatch(1)
        val resolution = resolver.resolve(StandardSourceEndpoint(host, 9)) {
            answer = it.getOrThrow(); complete.countDown()
        }
        check(complete.await(WAIT_SECONDS, TimeUnit.SECONDS) && resolution.drain(1_000))
        return answer to (modernCalls to legacyCalls)
    }
    check(probe("192.168.31.7", 34).let { (answer, calls) ->
        answer?.single()?.hostAddress == "192.168.31.7" && calls == (0 to 0)
    }) { "numeric IPv4 was sent to DNS" }
    check(probe("[2001:db8::7]", 34).let { (answer, calls) ->
        answer?.single()?.address?.size == 16 && calls == (0 to 0)
    }) { "numeric bracketed IPv6 was sent to DNS" }
    check(standardSourceLiteralAddress("fe80::1%wlan0") == null) {
        "ambiguous scoped IPv6 literal was accepted"
    }
    check(standardSourceLiteralAddress("192.0.2.1::") == null) {
        "IPv4 field before an expanding IPv6 gap was accepted"
    }
    check(standardSourceLoopbackAddresses("127.example.test") == null) {
        "hostname with a 127 prefix was globally resolved/classified as loopback"
    }
    check(standardSourceLoopbackAddresses("127.0.0.1")?.single()?.isLoopbackAddress == true &&
        standardSourceLoopbackAddresses("localhost")?.all { it.isLoopbackAddress } == true) {
        "fixed literal loopback policy rejected valid local endpoints"
    }
    check(probe("receiver.lan", 28).second == (0 to 1)) {
        "API 24-28 hostname did not use captured Network resolver fallback"
    }
    check(probe("receiver.lan", 29).second == (1 to 0)) {
        "API 29+ hostname did not use captured Network DnsResolver path"
    }
}

private fun blockingResolverIsOwnedAndDrained() {
    val entered = CountDownLatch(1)
    val interrupted = CountDownLatch(1)
    val transport = StandardTcpDialTransport(resolver = BlockingStandardSourceAddressResolver {
        entered.countDown()
        try {
            CountDownLatch(1).await()
            emptyList()
        } catch (_: InterruptedException) {
            interrupted.countDown()
            emptyList()
        }
    })
    transport.connect(endpoint)
    check(entered.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "resolver did not block" }
    check(transport.closeAndDrain(1_000)) { "resolver worker was reported drained while live" }
    check(interrupted.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "resolver was not cancelled" }
    awaitNoDialThread()
}

private fun priorityHeartbeatNeverBlocksBehindMediaWrite() {
    val socket = BlockingOutputSocket()
    val transport = StandardTcpDialTransport(socketFactory = { socket })
    val trace = CallbackTrace(transport)
    transport.connect(endpoint)
    check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    Thread({ transport.trySend(byteArrayOf(1)) }, "blocking-media-write").apply {
        isDaemon = true
        start()
    }
    check(socket.writeEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    val started = System.nanoTime()
    check(transport.trySendPriority(byteArrayOf(2))) { "priority lane rejected heartbeat" }
    check(TimeUnit.NANOSECONDS.toMillis(System.nanoTime() - started) < 100) {
        "priority heartbeat blocked behind media write"
    }
    check(transport.closeAndDrain(1_000)) { "blocked media/priority writers did not drain" }
    awaitNoDialThread()
}

private fun closeBeforeCandidatePublication() {
    val candidate = BlockingConnectSocket()
    val factoryEntered = CountDownLatch(1)
    val releaseFactory = CountDownLatch(1)
    val transport = StandardTcpDialTransport(socketFactory = {
        factoryEntered.countDown()
        check(releaseFactory.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "factory was not released" }
        candidate
    })
    val trace = CallbackTrace(transport)

    transport.connect(endpoint)
    check(factoryEntered.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "socket factory did not run" }
    transport.close()
    releaseFactory.countDown()

    check(candidate.closed.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
        "candidate created after close was not closed"
    }
    awaitNoDialThread()
    check(candidate.connectEntered.count == 1L) { "closed candidate entered connect" }
    check(!transport.hasPublishedCandidateForTesting())
    trace.checkOnlyClosed()
}

private fun closeDuringBlockingConnect() {
    val candidate = BlockingConnectSocket()
    val transport = StandardTcpDialTransport(socketFactory = { candidate })
    val trace = CallbackTrace(transport)

    transport.connect(endpoint)
    check(candidate.connectEntered.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "connect did not block" }
    check(transport.hasPublishedCandidateForTesting()) {
        "candidate must be atomically published before connect blocks"
    }
    check(!transport.trySend(byteArrayOf(1))) { "connecting socket accepted a write" }
    transport.close()

    check(candidate.closed.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "close did not reach candidate" }
    check(candidate.connectExited.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
        "Socket.close did not unblock connect"
    }
    awaitNoDialThread()
    check(!transport.hasPublishedCandidateForTesting())
    trace.checkOnlyClosed()
}

private fun failedConnectCleansCandidate() {
    val candidate = FailingConnectSocket()
    val transport = StandardTcpDialTransport(socketFactory = { candidate })
    val trace = CallbackTrace(transport)

    transport.connect(endpoint)
    check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "connect failure was not reported" }
    awaitNoDialThread()

    check(trace.failed.get() == 1)
    check(trace.connected.get() == 0)
    check(trace.closed.get() == 0)
    check(candidate.closeCalls.get() == 1) { "failed candidate was not closed exactly once" }
    check(!transport.hasPublishedCandidateForTesting()) { "failed candidate reference leaked" }
    transport.close()
    check(trace.closed.get() == 0) { "failure was followed by a second terminal callback" }
}

private fun successfulConnectCleansCandidateAfterEof() {
    val candidate = SuccessfulEofSocket()
    val transport = StandardTcpDialTransport(socketFactory = { candidate })
    val trace = CallbackTrace(transport)

    transport.connect(endpoint)
    check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "connect did not succeed" }
    check(transport.hasPublishedCandidateForTesting())
    candidate.releaseEof.countDown()
    check(trace.closedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "EOF did not close transport" }
    awaitNoDialThread()

    check(trace.connected.get() == 1)
    check(trace.closed.get() == 1)
    check(trace.failed.get() == 0)
    check(candidate.closeCalls.get() == 1) { "successful candidate was not closed exactly once" }
    check(!transport.hasPublishedCandidateForTesting()) { "successful candidate reference leaked" }
}

private fun closeCannotDeadlockAgainstReceiveCallback() {
    val socket = OneChunkSocket()
    val transport = StandardTcpDialTransport(socketFactory = { socket })
    val externalLock = Any()
    val bytesEntered = CountDownLatch(1)
    val closeOwnsExternal = CountDownLatch(1)
    val bytesExited = CountDownLatch(1)
    val closeExited = CountDownLatch(1)
    transport.onBytes = {
        bytesEntered.countDown()
        check(closeOwnsExternal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        synchronized(externalLock) { bytesExited.countDown() }
    }
    transport.connect(endpoint)
    check(socket.connected.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(bytesEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    Thread({
        synchronized(externalLock) {
            closeOwnsExternal.countDown()
            transport.close()
        }
        closeExited.countDown()
    }, "transport-concurrent-close-check").apply { isDaemon = true; start() }
    val closeCompleted = closeExited.await(WAIT_SECONDS, TimeUnit.SECONDS)
    val receiveCompleted = bytesExited.await(WAIT_SECONDS, TimeUnit.SECONDS)
    check(closeCompleted && receiveCompleted) {
        "transport lifecycle lock inverted against an external receive owner"
    }
    awaitNoDialThread()
}

private fun dialAcquisitionLeaseBlocksReplacementPathAtEveryPhysicalStage() {
    fun prove(
        label: String,
        authority: StandardSourceRouteAuthority,
        transport: StandardTcpDialTransport,
        entered: CountDownLatch,
        release: CountDownLatch,
        exactCancellationCount: () -> Int,
    ) {
        val replacementPublished = CountDownLatch(1)
        val drain = StandardSourceRouteDrainOwner(timeoutMs = 1_000)
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(entered.await(WAIT_SECONDS, TimeUnit.SECONDS)) { "$label was not entered" }
        drain.publish(drain.reserve(listOf(authority)),
            StandardSourcePathObservation(77, "replacement", null, null),
            { replacementPublished.countDown() }, { true })
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS)) {
            "$label allowed replacement path publication before stale dial acquisition drained"
        }
        release.countDown()
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "$label did not release replacement path after exact acquisition drain"
        }
        val cancellations = exactCancellationCount()
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS) && cancellations > 0) {
            "$label revocation did not cancel its exact resolver/socket: $cancellations"
        }
        check(transport.closeAndDrain(1_000) && drain.closeAndReport(emptyList(), 1_000))
    }

    run {
        val authority = StandardSourceRouteAuthority()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val cancelled = AtomicInteger(0)
        val resolver = object : StandardSourceAddressResolver {
            override fun resolve(endpoint: StandardSourceEndpoint,
                complete: (Result<List<java.net.InetAddress>>) -> Unit): StandardSourceAddressResolution {
                complete(Result.success(listOf(java.net.InetAddress.getLoopbackAddress())))
                return object : StandardSourceAddressResolution {
                    override fun cancel() { cancelled.incrementAndGet() }
                    override fun drain(timeoutMs: Long) = true
                }
            }
        }
        prove("resolver acquisition", authority,
            StandardTcpDialTransport(resolver = resolver, routeAuthority = authority,
                routeUseHook = { if (it == "resolver-create") {
                    entered.countDown(); release.await()
                } }),
            entered, release, cancelled::get)
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val socket = TrackedSocket()
        val transport = StandardTcpDialTransport(routeAuthority = authority,
            socketFactory = { socket }, routeUseHook = { if (it == "socket-create") {
                entered.countDown(); release.await()
            } })
        prove("socket creation", authority, transport, entered, release,
            socket.closeCalls::get)
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val entered = CountDownLatch(1); val release = CountDownLatch(1)
        val socket = object : TrackedSocket() {
            override fun connect(endpoint: SocketAddress?, timeout: Int) {
                throw SocketException("released revoked connect")
            }
        }
        prove("socket connect", authority,
            StandardTcpDialTransport(routeAuthority = authority, socketFactory = { socket },
                routeUseHook = { if (it == "connect") {
                    entered.countDown(); release.await()
                } }),
            entered, release, socket.closeCalls::get)
    }
}

private fun lateDnsTimeoutRetainsRouteLeaseUntilInterruptIgnoringResolverExits() {
    val authority = StandardSourceRouteAuthority()
    val entered = CountDownLatch(1)
    val release = CountDownLatch(1)
    val replacementPublished = CountDownLatch(1)
    val resolver = BlockingStandardSourceAddressResolver {
        entered.countDown()
        while (true) try { release.await(); break } catch (_: InterruptedException) { Unit }
        listOf(java.net.InetAddress.getLoopbackAddress())
    }
    val transport = StandardTcpDialTransport(
        connectTimeoutMs = 100,
        resolver = resolver,
        routeAuthority = authority,
    )
    val trace = CallbackTrace(transport)
    transport.connect(endpoint)
    check(entered.await(WAIT_SECONDS, TimeUnit.SECONDS))
    Thread.sleep(75)
    val drain = StandardSourceRouteDrainOwner(timeoutMs = 1_000)
    drain.publish(
        drain.reserve(listOf(authority)),
        StandardSourcePathObservation(88, "replacement-after-dns", null, null),
        { replacementPublished.countDown() },
        { true },
    )
    check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(!replacementPublished.await(150, TimeUnit.MILLISECONDS)) {
        "late DNS timeout released route authority while its exact resolver was live"
    }
    check(!authority.awaitDrained(0)) {
        "interrupt-ignoring DNS lost its acquisition lease before exit proof"
    }
    release.countDown()
    check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
    check(transport.closeAndDrain(1_000) && drain.closeAndReport(emptyList(), 1_000))
    awaitNoDialThread()
}

private fun everySocketPathRetainsExactOwnershipUntilCloseRetrySucceeds() {
    fun assertExactlyRetried(label: String, socket: ThrowOnceCloseSocket) {
        check(socket.closeCalls.get() == 2 && socket.successfulCloses.get() == 1) {
            "$label lost exact socket retry ownership: calls=${socket.closeCalls.get()} " +
                "success=${socket.successfulCloses.get()}"
        }
    }

    run {
        val socket = ThrowOnceCloseSocket()
        val factoryEntered = CountDownLatch(1)
        val releaseFactory = CountDownLatch(1)
        val factoryReturnCommitted = CountDownLatch(1)
        val transport = StandardTcpDialTransport(socketFactory = {
            factoryEntered.countDown()
            releaseFactory.await()
            factoryReturnCommitted.countDown()
            socket
        })
        transport.connect(endpoint)
        check(factoryEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        transport.close()
        releaseFactory.countDown()
        check(factoryReturnCommitted.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "unpublished candidate factory did not commit its socket return"
        }
        check(transport.closeAndDrain(1_000)) {
            "unpublished candidate close failure was reported drained"
        }
        assertExactlyRetried("unpublished candidate", socket)
    }
    run {
        val socket = ThrowOnceCloseSocket(failConnect = true)
        val transport = StandardTcpDialTransport(socketFactory = { socket })
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.closeAndDrain(1_000)) {
            "failed-connect socket close failure was reported drained"
        }
        assertExactlyRetried("failed connect", socket)
    }
    run {
        val socket = ThrowOnceCloseSocket(eofImmediately = true)
        val transport = StandardTcpDialTransport(socketFactory = { socket })
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.closedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.closeAndDrain(1_000)) {
            "worker-finalizer socket close failure was reported drained"
        }
        assertExactlyRetried("worker finalizer", socket)
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val socket = ThrowOnceCloseSocket()
        val transport = StandardTcpDialTransport(
            socketFactory = { socket },
            routeAuthority = authority,
        )
        val trace = CallbackTrace(transport)
        val replacementPublished = CountDownLatch(1)
        val drain = StandardSourceRouteDrainOwner(timeoutMs = 1_000)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        drain.publish(
            drain.reserve(listOf(authority)),
            StandardSourcePathObservation(99, "replacement-after-socket", null, null),
            { replacementPublished.countDown() },
            { true },
        )
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS)) {
            "Terminal/revoke published a replacement while failed-close reader lived"
        }
        check(!authority.awaitDrained(0)) {
            "blocked reader socket lost its route lease after failed close"
        }
        check(transport.closeAndDrain(1_000)) {
            "blocked reader did not drain after exact socket close retry"
        }
        assertExactlyRetried("Terminal/revoke blocked reader", socket)
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(drain.closeAndReport(emptyList(), 1_000))
    }
    awaitNoDialThread()
}

private fun socketCloseQuarantineRetainsRouteAuthorityUntilExactPhysicalClose() {
    fun replacementDrain(authority: StandardSourceRouteAuthority): Pair<StandardSourceRouteDrainOwner, CountDownLatch> {
        val published = CountDownLatch(1)
        val drain = StandardSourceRouteDrainOwner(timeoutMs = 1_000)
        drain.publish(
            drain.reserve(listOf(authority)),
            StandardSourcePathObservation(101, "replacement-after-retained-socket", null, null),
            { published.countDown() },
            { true },
        )
        return drain to published
    }

    run {
        val authority = StandardSourceRouteAuthority()
        val socket = ControlledCloseSocket(
            eofImmediately = true, failuresBeforeSuccess = 2, pauseSuccessfulClose = true,
        )
        val transport = StandardTcpDialTransport(socketFactory = { socket }, routeAuthority = authority)
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.closedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.successfulCloseEntered.await(WAIT_SECONDS, TimeUnit.SECONDS)) {
            "EOF did not retain the exact socket through two throwing closes"
        }
        val (drain, replacementPublished) = replacementDrain(authority)
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS) &&
            !authority.awaitDrained(0) && socket.closeCalls.get() == 3) {
            "two throwing closes released authority before the third exact close completed"
        }
        socket.releaseSuccessfulClose.countDown()
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(transport.closeAndDrain(1_000))
        check(socket.successfulCloses.get() == 1 && socket.maxConcurrentCloses.get() == 1)
        check(drain.closeAndReport(emptyList(), 1_000))
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val socket = ControlledCloseSocket(eofImmediately = true)
        val transport = StandardTcpDialTransport(socketFactory = { socket }, routeAuthority = authority)
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.closedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        waitUntil { socket.closeCalls.get() >= 2 }
        val (drain, replacementPublished) = replacementDrain(authority)
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS)) {
            "EOF released route authority after two failed closes"
        }
        check(!authority.awaitDrained(0)) {
            "EOF reported route drain before the exact socket physically closed"
        }
        check(!transport.closeAndDrain(25)) {
            "EOF socket reported process drain while repeated closes still failed"
        }
        socket.allowPhysicalClose()
        check(transport.closeAndDrain(1_000))
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.closeCalls.get() >= 3 && socket.successfulCloses.get() == 1)
        check(drain.closeAndReport(emptyList(), 1_000))
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val socket = ControlledCloseSocket(failConnect = true)
        val transport = StandardTcpDialTransport(socketFactory = { socket }, routeAuthority = authority)
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        waitUntil { socket.closeCalls.get() >= 3 }
        val (drain, replacementPublished) = replacementDrain(authority)
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS)) {
            "failed connect released route authority while close kept failing"
        }
        check(!transport.closeAndDrain(25)) {
            "failed-connect socket reported process drain before physical close"
        }
        socket.allowPhysicalClose()
        check(transport.closeAndDrain(1_000))
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.successfulCloses.get() == 1 && socket.maxConcurrentCloses.get() == 1)
        check(drain.closeAndReport(emptyList(), 1_000))
    }
    run {
        val authority = StandardSourceRouteAuthority()
        val socket = ControlledCloseSocket()
        val transport = StandardTcpDialTransport(socketFactory = { socket }, routeAuthority = authority)
        val trace = CallbackTrace(transport)
        transport.connect(endpoint)
        check(trace.connectedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.readEntered.await(WAIT_SECONDS, TimeUnit.SECONDS))
        val (drain, replacementPublished) = replacementDrain(authority)
        check(trace.failedSignal.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(!replacementPublished.await(100, TimeUnit.MILLISECONDS))
        check(!transport.closeAndDrain(25)) {
            "Terminal/revoke reported process drain before physical close"
        }
        socket.allowPhysicalClose()
        check(transport.closeAndDrain(1_000))
        check(replacementPublished.await(WAIT_SECONDS, TimeUnit.SECONDS))
        check(socket.successfulCloses.get() == 1 && socket.maxConcurrentCloses.get() == 1) {
            "Terminal/revoke double-closed or concurrently closed the exact socket"
        }
        check(drain.closeAndReport(emptyList(), 1_000))
    }
    awaitNoDialThread()
}

fun main() {
    blockingResolverIsOwnedAndDrained()
    resolverIgnoringInterruptStaysOwnedAndBounded()
    priorityHeartbeatNeverBlocksBehindMediaWrite()
    priorityThreadStartFailureTerminatesTransport()
    routeSwapAfterConnectCannotPublishReadyTransport()
    postConnectRouteSwapFencesEveryIoAndEvidencePath()
    routeRevocationWinsAfterClaimBeforePhysicalUse()
    routeRevocationOwnsFinalCallbackAndSuccessCommit()
    claimedRouteLeasesCannotLeakOnEarlyExitOrPriorityRace()
    platformCallbackEpochAndRouteRegistryNeverReviveStaleFacts()
    routeDrainSerializesPublicationAndKeepsStickyFailures()
    numericAddressesBypassDnsAndLegacyUsesOnlyCapturedNetworkResolver()
    closeBeforeCandidatePublication()
    closeDuringBlockingConnect()
    failedConnectCleansCandidate()
    successfulConnectCleansCandidateAfterEof()
    closeCannotDeadlockAgainstReceiveCallback()
    dialAcquisitionLeaseBlocksReplacementPathAtEveryPhysicalStage()
    lateDnsTimeoutRetainsRouteLeaseUntilInterruptIgnoringResolverExits()
    everySocketPathRetainsExactOwnershipUntilCloseRetrySucceeds()
    socketCloseQuarantineRetainsRouteAuthorityUntilExactPhysicalClose()
    println("ok: STANDARD TCP candidate publication and close-before/during-connect are race-safe")
    println("ok: STANDARD TCP terminal paths clear candidates, suppress late callbacks, and drain dial threads")
    println("ok: concurrent close cannot invert the transport lifecycle lock against receive callbacks")
}
