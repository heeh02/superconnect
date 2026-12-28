package com.superconnect.receiver

import com.superconnect.protocol.Channel
internal class StandardSourceSessionDriver(
    private val localPeerId: String, private val deviceName: String,
    private val endpoint: StandardSourceEndpoint, private val sourceProfile: ProductCapabilityProfileV2,
    private val store: PairSecretStore,
    private val transport: StandardSourceDialTransport = StandardTcpDialTransport(),
    private val crypto: StandardSourceAuthCrypto = AndroidStandardSourceAuthCrypto,
    private val trustedLocal: Boolean = false, private val log: (String) -> Unit = {},
    private val inputControl: StandardSourceInputControlPort = StandardSourceInputControlPort(),
    private val reducerFactory: () -> SessionReducer = { SessionReducer(
        localPeerId.toByteArray(Charsets.UTF_8), trustedLocal,
        SessionReducerSide.Initiator, SessionReducerMediaRole.Host) },
    private val deadlineFactory: () -> StandardSourceSessionDeadlineOwner =
        ::StandardSourceSessionDeadlineOwner,
) : StandardSourceRecoverySession {
    @Volatile override var onSnapshot: ((StandardSourceSessionSnapshot) -> Unit)? = null
    @Volatile override var onKeyframeRequested: (() -> Unit)? = null; @Volatile override var onPong: ((Long) -> Unit)? = null; @Volatile override var onMediaSubmitted: (() -> Unit)? = null
    private val lock = Any()
    private val artifacts = run {
        require(localPeerId.isNotBlank() && localPeerId.toByteArray(Charsets.UTF_8).size <= 128); val keys = crypto.newEnrollmentKeyPair()
        StandardSourceSessionArtifactOwner(StandardSourceSessionArtifact.EnrollmentKey(keys.first, keys.second))
    }
    private val resources = try { standardSourceAcquireSessionRuntime(reducerFactory,
        deadlineFactory, validateReducer = ::standardSourceRequireReceiverProgressGeneration) }
        catch (error: Throwable) { artifacts.close(); throw error }
    private val reducer get() = resources.first
    private var openOperation = 0L; private var peerId: String? = null
    private var peerFrameMetaVersion: Int? = null; private var peerMediaRecoveryVersion: Int? = null
    private var enrollmentOpen: StandardSourceEnrollmentOpen? = null
    private var candidateCredential = 0L
    private val recordMaterial = SecureRecordMaterialOwner()
    private var capability: StandardSourceCapabilityDriver? = null
    private var phase = StandardSourceSessionPhase.Idle
    private var failure: String? = null; private var failureClass: StandardSourceSessionFailure? = null
    private var terminal = false; private var transportCloseRequested = false
    private var pendingKeyframe = false; private val receiverProgress = StandardSourceReceiverProgressOwner()
    private val deadline get() = resources.second
    private val scheduler = deadline.scheduler
    private val mediaRecovery = StandardSourceMediaRecoveryOwner(
        scheduler, ::dispatch, { terminal },
        { pendingKeyframe = true }, log)
    private val media = StandardSourceSessionMediaOwner(transport::trySend,
        { onKeyframeRequested?.invoke() },
        { reason, classification -> dispatch { failTransport(reason, classification) } },
        { dispatch(::mediaSubmitted) }, reducer::sealFrame,
        recoveryAnchor = mediaRecovery::prepareAnchor,
        recoverySubmitted = mediaRecovery::localSubmitted,
        sendControl = { payload, video -> transport.trySendControl(payload, video, reducer::sealFrame) })
    private val dispatcher = StandardSourceSessionDispatch(
        transport::close, deadline::close, media::close, ::closeCapability, reducer::close,
        { onSnapshot }, { onKeyframeRequested }, lock,
        { transportCloseRequested }, { transportCloseRequested = false }, { terminal },
        { pendingKeyframe }, { pendingKeyframe = false },
        cleanupFailure = standardSourceCleanupFailureLogger(log),
    )
    private val ingress = StandardSourceSecureIngress(
        reducer = reducer, phase = { phase }, effects = ::execute,
        pong = { onPong?.invoke(it) },
        peerStopped = ::peerStopped,
        auth = { message -> when (message) {
            is AuthWireMessage.PairSecret -> receivePairSecret(message)
            is AuthWireMessage.AuthAck -> receiveAuthAck(message)
            is AuthWireMessage.Auth -> failTransport("unexpected source auth message")
        } },
        hello = ::receiveHelloAck, receiverProgress = ::receiveReceiverProgress,
        keyframe = mediaRecovery::request,
        recoveryAccepted = mediaRecovery::receiverAccepted,
        recoveryOutput = mediaRecovery::receiverOutput,
        capabilityProfile = { capability?.receiveProfile(it)
            ?: failTransport("capability profile before hello_ack") },
        capabilityIntent = { capability?.receiveIntent(it)
            ?: failTransport("capability intent before hello_ack") },
        legacyCapability = { capability?.receiveLegacyOrMalformed()
            ?: failTransport("legacy capability before hello_ack") },
        input = { source -> inputControl.consume(capability, source, ::failTransport) },
        inputReset = inputControl::reset,
        fail = ::failTransport,
    )
    init {
        try {
            transport.onConnected = { dispatch(::transportOpened) }
            transport.onBytes = { bytes -> dispatch { ingress.push(bytes) } }
            transport.onClosed = { dispatch(::transportClosed) }; transport.onFailure = { reason -> dispatch { transportFailed(reason) } }
            publish()
        } catch (error: Throwable) {
            artifacts.close()
            standardSourceRollbackSessionConstruction(dispatcher, transport, error); throw error
        }
    }
    override fun start() {
        dispatch {
            check(phase == StandardSourceSessionPhase.Idle && !terminal) { "source session already started" }
            if (!standardSourceNativeMarkerReady(StandardSourceSessionNative::nativeMarker, log))
                failLocal("Standard native marker missing")
            else execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_START)))
        }
    }
    override fun snapshot(): StandardSourceSessionSnapshot = synchronized(lock) { snapshotLocked() }
    override fun beginMedia(streamEpoch: Long, configuration: StandardSourceVideoConfiguration,
        configured: () -> Unit): Boolean {
        if (!synchronized(lock) { !terminal && phase == StandardSourceSessionPhase.Ready }) return false
        var created = false
        try {
            synchronized(lock) {
                if (terminal || phase != StandardSourceSessionPhase.Ready) return false
                if (!mediaRecovery.isActive() && peerMediaRecoveryVersion == 1) {
                    mediaRecovery.begin(streamEpoch)
                    created = true
                }
            }
        } catch (_: Throwable) {
            mediaRecovery.close()
            failLocal("source media recovery unavailable")
            return false
        }
        val started = media.begin(streamEpoch, configuration, configured)
        if (!started && created) mediaRecovery.close()
        return started
    }
    override fun reconfigureMedia(
        configuration: StandardSourceVideoConfiguration,
        configured: (Boolean) -> Unit,
    ): Boolean {
        if (!synchronized(lock) { !terminal && phase in setOf(
                StandardSourceSessionPhase.Ready, StandardSourceSessionPhase.Streaming) }) {
            return false
        }
        return media.reconfigure(configuration) { success -> dispatch {
            configured(success)
        } }
    }
    override fun resumeMedia(): Boolean = media.resumeAfterReconfigure()
    override fun submitMedia(accessUnit: StandardEncodedAccessUnit): Boolean =
        synchronized(lock) { !terminal && phase in setOf(
            StandardSourceSessionPhase.Ready, StandardSourceSessionPhase.Streaming) } &&
            media.offer(accessUnit)
    override fun sendHeartbeat(sequence: Long): Boolean = standardSourceSendHeartbeat(sequence,
        synchronized(lock) { !terminal && sequence > 0 && phase in setOf(
            StandardSourceSessionPhase.Ready, StandardSourceSessionPhase.Streaming) },
        transport, reducer::sealFrame) { dispatch {
            failTransport("heartbeat send failed", StandardSourceSessionFailure.Network) } }
    override fun mediaActivitySnapshot(): StandardSourceMediaLedgerSnapshot? = media.snapshot()
    override fun evidenceSnapshot(): StandardSourceEvidenceSnapshot? =
        standardSourceEvidenceSnapshot(::evidenceState, endpoint, localPeerId,
            transport::connectionBindingSha256, media::snapshot)
    internal fun mediaSnapshotForTesting(): StandardSourceMediaLedgerSnapshot? = media.snapshotForTesting()
    internal fun fireTimerForTesting(token: Long) = dispatch {
        if (!terminal) execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TIMER_FIRED, first = token))) }
    internal fun pendingTimerForTesting(): Long = synchronized(lock) { deadline.pendingToken() }
    internal fun artifactCountForTesting(): Int = synchronized(lock) { artifacts.size() }
    internal fun revokeControl(reason: String) = dispatch {
        if (!terminal) failTransport("source control authorization revoked: $reason",
            StandardSourceSessionFailure.UserCancelled)
    }
    private fun transportOpened() {
        if (terminal || openOperation == 0L) return
        val operation = openOperation
        openOperation = 0
        log("source handshake stage=transport_opened outcome=completed")
        execute(reducer.apply(SessionReducerEvent(
            SessionReducer.EVENT_TRANSPORT_OPENED, operation = operation)))
    }
    private fun receiveReceiverProgress(source: ByteArray) {
        receiverProgress.receive(source, phase)?.let { log("receiver_progress rejected: ${it.name}") }
        publish()
    }
    private fun receiveHelloAck(message: SessionHelloMessage) {
        if (reducer.phase() != SessionReducer.PHASE_HELLO || capability != null) return
        execute(reducer.observeRecordVersion(message.recordVersion))
        if (message.acceptedRole != "receiver" || "receiver" !in message.supportedRoles) {
            failTransport("receiver role not accepted")
            return
        }
        val remotePeer = message.peerId
        val identity = remotePeer.toByteArray(Charsets.UTF_8)
        if (remotePeer.isBlank() || identity.size > 128) return failTransport("invalid receiver identity")
        val frameMetaVersion = message.frameMetaVersion
        if (frameMetaVersion == null || frameMetaVersion < StandardSourceMediaContract.REQUIRED_VERSION) {
            failTransport("source frame metadata v2 required")
            return
        }
        val capabilityDriver = StandardSourceCapabilityDriver(
            generation = reducer.generation,
            sourceProfile = sourceProfile,
            sendControl = ::sendControlSource,
            fatal = ::failTransport,
            log = log,
        )
        capability = capabilityDriver
        if (!capabilityDriver.observeHelloAck(message)) return
        deadline.helloAccepted(::deadlineFired)
        peerId = remotePeer
        peerFrameMetaVersion = frameMetaVersion
        peerMediaRecoveryVersion = message.mediaRecoveryVersion
        val challenge = message.challenge?.let(artifacts::putCopy) ?: 0L
        val peerKey = message.enrollmentKey?.let(artifacts::putCopy) ?: 0L
        val authVersion = message.authVersion ?: 0
        execute(reducer.apply(SessionReducerEvent(
            type = SessionReducer.EVENT_PEER_HELLO_ACK,
            first = challenge,
            second = peerKey,
            authVersion = authVersion,
            flag = message.needsPairing ?: false,
            identity = identity,
        )))
    }
    private fun receivePairSecret(message: AuthWireMessage.PairSecret) {
        val pending = enrollmentOpen ?: return failTransport("unexpected pair_secret")
        val peerKey = bytes(pending.peerKey)
        val localKey = enrollmentKey(reducer.localEnrollmentKey)
        if (peerKey == null || localKey == null) {
            return failTransport("malformed pair_secret")
        }
        try {
            val credential = artifacts.takeOpenedPairSecret(crypto, localKey.privateKey, peerKey, message)
            candidateCredential = credential
            enrollmentOpen = null
            execute(reducer.apply(SessionReducerEvent(
                type = SessionReducer.EVENT_ENROLLMENT_OPENED,
                operation = pending.operation,
                first = credential,
            )))
        } catch (_: Exception) {
            failTransport("pair_secret authentication failed",
                StandardSourceSessionFailure.AuthenticationRejected)
        }
    }
    private fun receiveAuthAck(message: AuthWireMessage.AuthAck) {
        val proofArtifact = artifacts.putCopy(message.proof)
        try {
            execute(reducer.apply(SessionReducerEvent(
                type = SessionReducer.EVENT_PEER_AUTH_ACK,
                first = proofArtifact,
            )))
        } finally {
            // The reducer may ignore out-of-phase auth_ack; this event-scoped proof is never retained by an unauthenticated peer.
            artifacts.remove(proofArtifact)
        }
    }
    private fun execute(effects: List<SessionReducerEffect>) {
        var closeTransport = false
        for (effect in effects) {
            if (terminal) return
            when (effect.type) {
                SessionReducer.EFFECT_OPEN_TRANSPORT -> {
                    if (effect.operation == 0L || openOperation != 0L) return failLocal(
                        "invalid open transport effect")
                    openOperation = effect.operation
                    phase = StandardSourceSessionPhase.Dialing
                    publish()
                    transport.connect(endpoint)
                }
                SessionReducer.EFFECT_ARM_TIMER -> armTimer(effect.timerToken)
                SessionReducer.EFFECT_CANCEL_TIMER -> deadline.cancel(effect.timerToken)
                SessionReducer.EFFECT_SEND_HELLO -> sendHello(effect)
                SessionReducer.EFFECT_LOAD_CREDENTIAL -> loadCredential(effect)
                SessionReducer.EFFECT_OPEN_ENROLLMENT -> openEnrollment(effect)
                SessionReducer.EFFECT_CREATE_AUTH_PROOF -> createAuthProof(effect)
                SessionReducer.EFFECT_SEND_AUTH -> sendAuth(effect)
                SessionReducer.EFFECT_VERIFY_MUTUAL_PROOF -> verifyMutualProof(effect)
                SessionReducer.EFFECT_WRITE_CREDENTIAL -> writeCredential(effect)
                SessionReducer.EFFECT_CANCEL_CREDENTIAL_WRITE -> releaseCandidateCredential()
                SessionReducer.EFFECT_PREPARE_RECORD_CONTEXT -> execute(
                    recordMaterial.prepare(reducer, effect.operation))
                SessionReducer.EFFECT_ACTIVATE_RECORDS -> {
                    val activated = reducer.recordsActivated(effect.operation, true)
                    execute(activated)
                }
                SessionReducer.EFFECT_DISPOSE_RECORDS -> recordMaterial.close()
                SessionReducer.EFFECT_COMMIT_CAPABILITIES -> commitCapabilities(effect)
                SessionReducer.EFFECT_NOTIFY_READY -> {
                    phase = StandardSourceSessionPhase.Ready
                    if (!receiverProgress.begin(reducer.generation)) return failLocal(
                        "invalid receiver progress generation")
                    publish()
                }
                SessionReducer.EFFECT_NOTIFY_STREAMING -> {
                    phase = StandardSourceSessionPhase.Streaming
                    publish()
                }
                SessionReducer.EFFECT_CLOSE_TRANSPORT -> closeTransport = true
                SessionReducer.EFFECT_NOTIFY_CLOSED -> settle(StandardSourceSessionPhase.Closed, null)
                SessionReducer.EFFECT_NOTIFY_FATAL -> {
                    if (failureClass == null) failureClass = standardSourceFailureForFatal(
                        effect.fatalReason)
                    settle(StandardSourceSessionPhase.Failed,
                        standardSourceFatalMessage(effect.fatalReason, failure))
                }
                else -> failLocal("unexpected initiator effect ${effect.type}")
            }
        }
        if (closeTransport) transportCloseRequested = true
    }
    private fun sendHello(effect: SessionReducerEffect) {
        val publicKey = enrollmentKey(effect.localEnrollmentKey)?.publicKey
            ?: return failTransport("source enrollment key missing")
        if (!standardSourceWriteHello(localPeerId, deviceName, effect.authVersion, publicKey,
                ::sendControlSource, log)) failTransport("hello send failed", StandardSourceSessionFailure.Network)
        else {
            phase = StandardSourceSessionPhase.Authenticating
            publish()
        }
    }
    private fun loadCredential(effect: SessionReducerEffect) {
        val remote = peerId ?: return failTransport("credential peer missing")
        val secret = store.secret(remote)
        execute(reducer.apply(SessionReducerEvent(
            type = SessionReducer.EVENT_CREDENTIAL_LOADED,
            credentialState = if (secret == null) SessionReducer.CREDENTIAL_MISSING
                else SessionReducer.CREDENTIAL_PRESENT,
            operation = effect.operation,
            first = secret?.let(artifacts::takeBytes) ?: 0L,
        )))
    }
    private fun openEnrollment(effect: SessionReducerEffect) {
        if (effect.operation == 0L || effect.peerEnrollmentKey == 0L) {
            return failTransport("enrollment artifacts missing")
        }
        enrollmentOpen = StandardSourceEnrollmentOpen(effect.operation, effect.peerEnrollmentKey)
    }
    private fun createAuthProof(effect: SessionReducerEffect) {
        val secret = bytes(effect.credential)
        val challenge = bytes(effect.challenge)
        val remote = peerId
        if (secret == null || challenge == null || remote == null) {
            return failTransport("auth proof artifacts missing")
        }
        try {
            val (proofArtifact, challengeArtifact) = artifacts.takeAuthProof(
                crypto, secret, localPeerId, remote, challenge)
            val initiatorChallenge = bytes(challengeArtifact)
                ?: return failTransport("local auth challenge missing")
            recordMaterial.captureInitiator(secret, challenge, initiatorChallenge)
            execute(reducer.apply(SessionReducerEvent(
                type = SessionReducer.EVENT_AUTH_PROOF_CREATED,
                operation = effect.operation,
                first = proofArtifact,
                second = challengeArtifact,
            )))
        } catch (_: Exception) {
            failTransport("auth proof creation failed", StandardSourceSessionFailure.AuthenticationRejected)
        }
    }
    private fun sendAuth(effect: SessionReducerEffect) {
        val proof = bytes(effect.proof)
        val challenge = bytes(effect.challenge)
        val payload = if (proof == null || challenge == null) null else
            AuthWireNative.encode(AuthWireMessage.Auth(proof, challenge))
        if (payload == null || !sendControlSource(payload)) {
            failTransport("auth send failed", StandardSourceSessionFailure.Network)
        }
    }
    private fun verifyMutualProof(effect: SessionReducerEffect) {
        val secret = bytes(effect.credential)
        val proof = bytes(effect.proof)
        val challenge = bytes(effect.challenge)
        val remote = peerId
        val valid = try {
            secret != null && proof != null && challenge != null && remote != null &&
                crypto.verifyProof(proof, secret, localPeerId, remote, challenge)
        } catch (_: Exception) { false }
        try { execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_MUTUAL_PROOF_VERIFIED,
            operation = effect.operation, flag = valid)))
        } finally {
            // The verifier completion is the last consumer of the transcript. A successful
            // enrollment write is synchronous and is driven recursively above before this clears.
            candidateCredential = 0L; enrollmentOpen = null; artifacts.clear()
        }
    }
    private fun writeCredential(effect: SessionReducerEffect) {
        val remote = peerId
        val secret = bytes(effect.credential)
        val success = effect.credential == candidateCredential && remote != null && secret != null &&
            when (store.storeIfAbsent(secret, remote)) {
                PairSecretWriteResult.Inserted, PairSecretWriteResult.Unchanged -> {
                    val persisted = store.secret(remote)
                    try { persisted?.contentEquals(secret) == true } finally { persisted?.fill(0) }
                }
                PairSecretWriteResult.Conflict, PairSecretWriteResult.Unavailable -> false
            }
        execute(reducer.apply(SessionReducerEvent(
            type = SessionReducer.EVENT_CREDENTIAL_WRITE_COMPLETED,
            operation = effect.operation,
            flag = success,
        )))
        if (success) releaseCandidateCredential()
    }
    private fun commitCapabilities(effect: SessionReducerEffect) {
        if (!trustedLocal && !reducer.snapshot().recordsActive) {
            return failTransport("capability commit before authenticated records")
        }
        phase = StandardSourceSessionPhase.Negotiating
        publish()
        val active = capability ?: return failTransport("capability driver missing")
        active.begin(effect.operation) { operation, success ->
            dispatch {
                if (!terminal) execute(reducer.apply(SessionReducerEvent(
                    type = SessionReducer.EVENT_CAPABILITIES_COMMITTED,
                    operation = operation,
                    flag = success,
                )))
            }
        }
    }
    private fun armTimer(token: Long) {
        if (token == 0L || deadline.hasTimer()) return failLocal("invalid session timer")
        deadline.arm(token, ::deadlineFired)
    }

    private fun deadlineFired(token: Long, ticket: Long) = dispatch {
        if (!terminal && deadline.isCurrent(token, ticket)) execute(reducer.apply(
            SessionReducerEvent(SessionReducer.EVENT_TIMER_FIRED, first = token)))
    }
    private fun transportClosed() {
        if (terminal) return
        execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_CLOSED)))
    }

    /** A canonical peer BYE is an intentional terminal stop, unlike an EOF. */
    private fun peerStopped() {
        if (terminal) return
        failure = "peer stopped"
        failureClass = StandardSourceSessionFailure.UserCancelled
        execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CLOSE_REQUESTED)))
        if (!terminal) settle(StandardSourceSessionPhase.Closed, failure)
        transportCloseRequested = true
    }
    private fun transportFailed(reason: String) {
        if (terminal) return
        failure = "TCP: $reason"
        failureClass = StandardSourceSessionFailure.Network
        execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_FAILED)))
    }
    private fun failTransport(reason: String, classification: StandardSourceSessionFailure =
        StandardSourceSessionFailure.ProtocolIncompatible) {
        if (terminal) return
        failure = reason
        failureClass = classification
        execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_TRANSPORT_FAILED)))
    }
    private fun failLocal(reason: String) {
        failure = reason
        failureClass = StandardSourceSessionFailure.ProtocolIncompatible
        settle(StandardSourceSessionPhase.Failed, reason)
        transportCloseRequested = true
    }
    private fun settle(next: StandardSourceSessionPhase, reason: String?) {
        if (terminal) return
        terminal = true
        phase = next
        failure = failure ?: reason
        deadline.cancelAll()
        enrollmentOpen = null; candidateCredential = 0L; artifacts.close(); recordMaterial.close()
        mediaRecovery.close()
        runCatching { inputControl.reset("source_session_closed") }
        runCatching(::closeCapability)
        receiverProgress.disconnect()
        publish()
    }
    private fun mediaSubmitted() {
        if (terminal) return
        if (phase == StandardSourceSessionPhase.Ready) execute(reducer.apply(SessionReducerEvent(
            SessionReducer.EVENT_STREAMING_STARTED))) else if (phase !=
            StandardSourceSessionPhase.Streaming) return failTransport("media submitted before Ready")
        onMediaSubmitted?.invoke()
    }
    private fun closeCapability() { val owned = capability ?: return; owned.close(); if (capability === owned) capability = null }
    private fun bytes(id: Long): ByteArray? = artifacts.borrowBytes(id)
    private fun enrollmentKey(id: Long) = artifacts.borrowEnrollment(id)
    private fun releaseCandidateCredential() { val owned = candidateCredential; candidateCredential = 0L
        if (owned != 0L) artifacts.remove(owned) }
    private fun sendControlSource(value: ByteArray): Boolean =
        transport.sendSourceControl(value, reducer::sealFrame)
    private fun snapshotLocked() = StandardSourceSessionSnapshot(reducer.generation, phase, peerId,
        peerFrameMetaVersion, failure, receiverProgress.snapshot(), failureClass)
    private fun evidenceState() = synchronized(lock) {
        StandardSourceEvidenceState(terminal, snapshotLocked(), capability?.resolvedIntent(),
            peerId, reducer.generation)
    }
    private fun publish() = dispatcher.publish(snapshotLocked())
    private fun dispatch(action: () -> Unit): Unit = dispatcher.dispatch(action)
    override fun close() = dispatch {
        if (!terminal) execute(reducer.apply(SessionReducerEvent(SessionReducer.EVENT_CLOSE_REQUESTED)))
        if (!terminal) settle(StandardSourceSessionPhase.Closed, null)
        transportCloseRequested = true
    }
    override fun closeAndDrain(timeoutMs: Long): Boolean = standardSourceCloseAndDrain(
        ::close, dispatcher::awaitCleanupComplete, transport::closeAndDrain, log, timeoutMs,
    ); companion object { @JvmField val compositionMarker = "sc_android_standard_source_session_v1" }
}
