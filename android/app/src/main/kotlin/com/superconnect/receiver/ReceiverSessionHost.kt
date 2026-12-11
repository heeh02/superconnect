package com.superconnect.receiver

import com.superconnect.protocol.Channel
import com.superconnect.protocol.FrameCodec
import java.util.concurrent.Executors
import java.util.concurrent.ScheduledFuture
import java.util.concurrent.TimeUnit

/**
 * Owns pending sessions, the one authenticated active peer, and authentication deadlines across
 * every listener. Decoder/input callbacks are routed only for the peer that atomically claimed the slot.
 */
class ReceiverSessionHost(
    private val caps: ReceiverCaps,
    private val deviceName: String,
    private val peerId: String,
    private val authorizedCapabilities: Long = CapabilityNegotiation.BASELINE_RECEIVER_CAPABILITIES,
    private val intentProductProfileV2: ProductCapabilityProfileV2 =
        ProductCapabilityProfileV2.baselineReceiver(),
    private val trustGate: ((peerId: String, deviceName: String, isLocalhost: Boolean, ownerId: Int,
                             hasMacEphPub: Boolean, onPromptStarted: () -> Unit,
                             onResult: (Session.TrustDecision) -> Unit) -> Unit)? = null,
    private val log: (String) -> Unit = {},
) {
    internal data class ActiveBinding(
        val generation: Long,
        val remotePeerId: String,
        val listenerOrigin: ListenerOrigin,
        val inputPolicy: IntentV2InputPolicy,
        val activeOwnerCount: Int,
        val transportBindingSha256: String,
    )
    /** True means the UI/decoder accepted ownership of the exact payload array. */
    var onVideo: ((ReceivedVideoAccessUnit) -> Boolean)? = null
    var onVideoConfig: ((width: Int, height: Int, codec: String, hdr: String, lowLatency: Boolean) -> Unit)? = null
    internal var onPresentationFact: ((ReceiverPresentationFact) -> Unit)? = null
    var onAuthorized: ((authorized: Boolean, generation: Long) -> Unit)? = null
    var onPeerClosed: ((ownerId: Int) -> Unit)? = null
    internal var onRecoveryAnchor: ((MediaRecoveryIdentity) -> Unit)? = null

    private val lock = Any()
    private val admission = SessionAdmission()
    private val peers = mutableMapOf<Int, TcpPeer>()
    private val sessions = mutableMapOf<Int, Session>()
    private data class Deadline(val token: Long, val future: ScheduledFuture<*>)
    private val deadlines = mutableMapOf<Int, Deadline>()
    private val scheduler = Executors.newSingleThreadScheduledExecutor { runnable ->
        Thread(runnable, "sc-admission-deadline").apply { isDaemon = true }
    }
    @Volatile private var activePeer: TcpPeer? = null
    private var disposed = false

    fun accept(peer: TcpPeer) {
        val actions = synchronized(lock) {
            if (disposed) null else admission.apply(AdmissionEvent(AdmissionEventKind.Accepted, peer.id))
        }
        if (actions == null) { peer.close(); return }
        val timer = actions.firstOrNull { it.kind == AdmissionActionKind.StartAuthTimer }
        if (timer == null) {
            val capacity = actions.any { it.kind == AdmissionActionKind.RejectCapacity }
            val reason = if (capacity) {
                "session_capacity"
            } else {
                "session_busy"
            }
            log("reject peer=${peer.id} origin=${peer.origin} reason=$reason")
            peer.sendAndClose(errorFrame(if (capacity) ControlEnvelopeErrorReason.SessionCapacity
                else ControlEnvelopeErrorReason.SessionBusy))
            return
        }

        val session = Session(
            frameWriter = peer,
            listenerOrigin = peer.origin,
            ownerId = peer.id,
            caps = caps,
            deviceName = deviceName,
            peerId = peerId,
            authorizedCapabilities = authorizedCapabilities,
            productProfileV2 = intentProductProfileV2,
            log = log,
        )
        session.trustGate = trustGate
        session.onAuthenticationReady = { claim(peer) }
        session.onPairingPromptStarted = {
            extendPairingDeadline(peer.id)
            if (activePeer == null) {
                onPresentationFact?.invoke(
                    ReceiverPresentationFact.admissionAwaitingApproval(peer.id.toLong()))
            }
        }
        session.onAdmissionRejected = { peer.closeAfterWrites() }
        session.onVideo = { frame ->
            if (activePeer?.id != peer.id) false else onVideo?.invoke(frame) == true
        }
        session.onVideoConfig = { width, height, codec, hdr, lowLatency ->
            if (activePeer?.id == peer.id) onVideoConfig?.invoke(width, height, codec, hdr, lowLatency)
        }
        session.onAuthorized = { authorized, generation ->
            if (authorized || activePeer?.id == peer.id) onAuthorized?.invoke(authorized, generation)
        }
        session.onCapabilityCommitted = { projection ->
            if (activePeer?.id == peer.id) {
                onPresentationFact?.invoke(ReceiverPresentationFact.capabilityCommitted(
                    peer.id.toLong(), ReceiverProjection.fromNative(projection.toLong())))
            }
        }
        session.onFatal = {
            onPresentationFact?.invoke(ReceiverPresentationFact.sessionFailed(peer.id.toLong()))
        }
        session.onReady = {
            if (activePeer?.id == peer.id) {
                onPresentationFact?.invoke(ReceiverPresentationFact.sessionReady(peer.id.toLong()))
            }
        }
        session.recoveryCallbacks.onAnchor = { identity ->
            if (activePeer?.id == peer.id) onRecoveryAnchor?.invoke(identity)
        }

        val installed = synchronized(lock) {
            if (disposed) {
                false
            } else {
                peers[peer.id] = peer
                sessions[peer.id] = session
                replaceDeadlineLocked(peer.id, timer.token, timer.timeoutMs)
                true
            }
        }
        if (!installed) { session.dispose(); peer.close(); return }
        peer.onBytes = session::onBytes
        peer.onClosed = { peerClosed(peer.id) }
        if (activePeer == null) {
            onPresentationFact?.invoke(ReceiverPresentationFact.admissionAccepted(peer.id.toLong()))
        }
    }

    fun trySendToActive(channel: Int, flags: Int, payload: ByteArray): Boolean {
        val selected = synchronized(lock) {
            val peer = activePeer ?: return@synchronized null
            val session = sessions[peer.id] ?: return@synchronized null
            Pair(peer, session)
        } ?: return false
        val sealed = selected.second.sealApplicationFrame(channel, flags, payload) ?: return false
        return selected.first.trySend(sealed)
    }

    /** Reliable CONTROL reset admission for the Rust input-ownership effect executor. */
    fun sendInputReset(reason: String): Boolean {
        val payload = InputOwnershipNative.nativeEncodeInputReset(reason) ?: return false
        return trySendToActive(Channel.CONTROL.value, 0, payload)
    }

    /** Session-owned, reliable and replaceable receiver telemetry. Stale callbacks fail closed. */
    fun trySendReceiverProgress(sessionGeneration: Long, json: String): Boolean {
        val selected = synchronized(lock) {
            val active = activePeer ?: return@synchronized null
            val session = sessions[active.id] ?: return@synchronized null
            if (session.generation != sessionGeneration) null else Pair(active, session)
        } ?: return false
        val payload = json.toByteArray(Charsets.UTF_8)
        val sealed = selected.second.sealApplicationFrame(Channel.CONTROL.value, 0, payload)
            ?: return false
        return selected.first.trySendReceiverProgress(sealed)
    }

    fun requestKeyframeFromActive() {
        val session = synchronized(lock) {
            activePeer?.id?.let { sessions[it] }
        }
        session?.requestKeyframe()
    }

    internal fun sendRecoveryControl(type: MediaRecoveryWireType, identity: MediaRecoveryIdentity): Boolean {
        val session = synchronized(lock) { activePeer?.id?.let { sessions[it] } } ?: return false
        return runCatching { session.recoveryCallbacks.send(type, identity); true }.getOrDefault(false)
    }

    /** IDs are derived from platform-owned timer resources; capacity/state remain Rust-authoritative. */
    internal fun pendingIds(): List<Int> = synchronized(lock) {
        if (disposed) emptyList() else deadlines.keys.sorted()
    }

    internal fun activePeerId(): Int = activePeer?.id ?: -1

    internal fun activeBinding(): ActiveBinding? {
        val selected = synchronized(lock) {
            val peer = activePeer ?: return@synchronized null
            val session = sessions[peer.id] ?: return@synchronized null
            val activeOwnerCount = if (admission.snapshot().activeId == peer.id) 1 else 0
            val transportBinding = peer.connectionBindingSha256() ?: return@synchronized null
            Pair(session, Triple(peer.origin, activeOwnerCount, transportBinding))
        } ?: return null
        val binding = selected.first.runtimeBinding() ?: return null
        return ActiveBinding(
            selected.first.generation, binding.remotePeerId, selected.second.first,
            binding.inputPolicy, selected.second.second, selected.second.third,
        )
    }

    private fun claim(peer: TcpPeer): Boolean = synchronized(lock) {
        if (disposed) return@synchronized false
        val actions = admission.apply(AdmissionEvent(AdmissionEventKind.Authenticated, peer.id))
        cancelDeadlinesLocked(actions)
        if (actions.any { it.kind == AdmissionActionKind.Claim }) {
            activePeer = peer
            onPresentationFact?.invoke(
                ReceiverPresentationFact.admissionAuthenticated(peer.id.toLong()))
            true
        } else {
            false
        }
    }

    private fun extendPairingDeadline(ownerId: Int) {
        synchronized(lock) {
            if (disposed) return
            val actions = admission.apply(AdmissionEvent(AdmissionEventKind.PairingPrompt, ownerId))
            cancelDeadlinesLocked(actions)
            val timer = actions.firstOrNull { it.kind == AdmissionActionKind.StartPairingTimer } ?: return
            replaceDeadlineLocked(ownerId, timer.token, timer.timeoutMs)
        }
    }

    private fun replaceDeadlineLocked(ownerId: Int, token: Long, timeoutMs: Long) {
        check(token > 0)
        deadlines.remove(ownerId)?.future?.cancel(false)
        val future = scheduler.schedule(
            { admissionTimedOut(ownerId, token) },
            timeoutMs,
            TimeUnit.MILLISECONDS,
        )
        deadlines[ownerId] = Deadline(token, future)
    }

    private fun cancelDeadlinesLocked(actions: List<AdmissionAction>) {
        actions.filter { it.kind == AdmissionActionKind.CancelTimer }.forEach { action ->
            val deadline = deadlines[action.id]
            if (deadline?.token == action.token) {
                deadlines.remove(action.id)?.future?.cancel(false)
            }
        }
    }

    private fun admissionTimedOut(ownerId: Int, token: Long) {
        var peer: TcpPeer? = null
        var session: Session? = null
        var released = false
        var noConnections = false
        synchronized(lock) {
            if (disposed) return
            val actions = admission.apply(AdmissionEvent(AdmissionEventKind.TimedOut, ownerId, token))
            if (actions.any { it.kind == AdmissionActionKind.Close }) {
                check(actions.any { it.kind == AdmissionActionKind.PendingReleased })
                if (deadlines[ownerId]?.token == token) deadlines.remove(ownerId)
                peer = peers.remove(ownerId)
                session = sessions.remove(ownerId)
                peer?.onClosed = null
                released = true
                val snapshot = admission.snapshot()
                noConnections = snapshot.activeId < 0 && snapshot.pendingCount == 0
            }
        }
        session?.dispose()
        peer?.close()
        if (released) onPeerClosed?.invoke(ownerId)
        if (released && noConnections) {
            onPresentationFact?.invoke(
                ReceiverPresentationFact.admissionRejected(ownerId.toLong()))
        }
    }

    private fun peerClosed(ownerId: Int) {
        var session: Session? = null
        var closedGeneration = 0L
        var activeClosed = false
        var released = false
        var noConnections = false
        synchronized(lock) {
            if (disposed) return
            peers.remove(ownerId)
            session = sessions.remove(ownerId)
            closedGeneration = session?.generation ?: 0
            val actions = admission.apply(AdmissionEvent(AdmissionEventKind.Closed, ownerId))
            cancelDeadlinesLocked(actions)
            activeClosed = actions.any { it.kind == AdmissionActionKind.ActiveReleased }
            released = activeClosed || actions.any { it.kind == AdmissionActionKind.PendingReleased }
            if (activeClosed) {
                check(activePeer?.id == ownerId)
                activePeer = null
            }
            val snapshot = admission.snapshot()
            noConnections = snapshot.activeId < 0 && snapshot.pendingCount == 0
        }
        session?.dispose()
        if (released || session != null) onPeerClosed?.invoke(ownerId)
        if (activeClosed && closedGeneration > 0) onAuthorized?.invoke(false, closedGeneration)
        if (activeClosed || (released && noConnections)) {
            onPresentationFact?.invoke(
                ReceiverPresentationFact.sessionClosed(ownerId.toLong()))
        }
    }

    fun dispose() {
        val ownedPeers: List<TcpPeer>
        val ownedSessions: List<Session>
        var activeGeneration = 0L
        synchronized(lock) {
            if (disposed) return
            disposed = true
            deadlines.values.forEach { it.future.cancel(false) }
            deadlines.clear()
            ownedPeers = peers.values.toList()
            ownedSessions = sessions.values.toList()
            activeGeneration = activePeer?.id?.let { sessions[it]?.generation } ?: 0
            sessions.keys.toList().forEach { ownerId ->
                admission.apply(AdmissionEvent(AdmissionEventKind.Closed, ownerId))
            }
            peers.clear()
            sessions.clear()
            activePeer = null
            admission.close()
        }
        ownedSessions.forEach { it.dispose() }
        ownedPeers.forEach { it.close() }
        scheduler.shutdownNow()
        if (activeGeneration > 0) onAuthorized?.invoke(false, activeGeneration)
    }

    private fun errorFrame(reason: Int): ByteArray {
        val payload = ControlEnvelopeNative.nativeEncodeError(reason)
            ?: throw IllegalStateException("unsupported typed error reason")
        return FrameCodec.encode(Channel.CONTROL, 0, payload)
    }
}
