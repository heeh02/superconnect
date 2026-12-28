package com.superconnect.receiver
import java.util.concurrent.TimeUnit
/** Sole recovery/session owner; MediaProjection/encoder live in the outer FGS graph. */
internal class StandardSourceConnectionRecoveryOwner(
    private val endpoint: StandardSourceEndpoint,
    private val platform: StandardSourceConnectionPlatform,
    private val createSession: (StandardSourceDialTransport) -> StandardSourceRecoverySession,
    private val executor: StandardSourceRecoveryExecutor = StandardSourceRecoverySerialExecutor(),
    firstRequestId: Long = StandardSourceRecoverySeed.take(),
    private val heartbeatIntervalMs: Long = 5_000,
    private val heartbeatTimeoutMs: Long = 3_000,
    private val firstFrameTimeoutMs: Long = 3_000,
    private val mediaProgressTimeoutMs: Long = 15_000,
    private val mediaProgressGraceMs: Long = 3_000,
    private val log: (String) -> Unit = {},
) : AutoCloseable {
    private val validated = standardSourceValidateRecoveryOwner(platform, heartbeatIntervalMs, heartbeatTimeoutMs, firstFrameTimeoutMs, mediaProgressTimeoutMs, mediaProgressGraceMs)
    private val resources = standardSourceAcquireRecoveryOwnerResources(platform, { StandardSourceConnectionRecoveryRuntime(firstRequestId) }, { StandardSourceRecoveryMediaRoute(::enterPlatformTerminal) })
    private val stateLock = Any(); private val runtime = resources.first; private val mediaRoute = resources.second
    private val residualSessions = StandardSourceResidualSessions()
    private val cancellations = StandardSourceRetryableCancellations(residualSessions, ::cancellationFailed)
    private val cancellationSlots = StandardSourceRecoveryCancellationSlots(cancellations)
    private val evidenceState = StandardSourceRecoveryEvidenceState(); private val mediaProgress: StandardSourceMediaProgressWatchdog =
        StandardSourceMediaProgressWatchdog(executor, mediaProgressTimeoutMs, mediaProgressGraceMs,
            { requestCurrentKeyframe() }, { attachment?.fatal?.invoke(it) })
    private val stopCompletion = java.util.concurrent.CountDownLatch(1)
    private val timers = mutableMapOf<Long, StandardSourceRecoveryTask>(); private val endpoints = mutableMapOf<Long, String>()
    private var nextEndpointId = firstRequestId; private var nextBindingToken = firstRequestId
    private var pathGeneration = 0L; private var lastObservation: StandardSourcePathObservation? = null
    private var binding: StandardSourceRecoveryBinding? = null; private var pinnedPeerId: String? = null
    private var attachment: StandardSourceMediaAttachment? = null; private var lastFailedDiscovery: String? = null
    private val mediaOwner = StandardSourceConnectionRecoveryMediaOwner(
        executor, firstFrameTimeoutMs, mediaProgress, cancellationSlots, mediaRoute,
        { binding }, { attachment }, ::enqueue, ::failBinding, { terminalDetail = it },
        ::syncEvidence, ::publish, log, ::acceptingResize,
    )
    private var suppressSameDiscovery = false; private var accepting = true
    private var started = false; private var stopped = false; private var stopStarted = false; private var stopLocalSuccess = true; private var executorDrained = false
    private var platformTerminal = false; private var terminalDetail: String? = null
    private var terminalReason: StandardSourceConnectionTerminal? = null
    private var recoveryFailure: StandardSourceConnectionFailure? = null
    private var terminalDelivered = false
    private var lastLoggedPhase: StandardSourceRecoveryPhase? = null
    private var lastLoggedFailure: String? = null
    private var published = StandardSourceRecoverySnapshot(firstRequestId, StandardSourceRecoveryPhase.Idle, null, null, null, null, null)
    @Volatile var onSnapshot: ((StandardSourceRecoverySnapshot) -> Unit)? = null
    fun start() = enqueue {
        if (started || stopped) return@enqueue
        started = true
        runCatching {
            execute(runtime.start(), allowSameDiscovery = true)
            platform.start { observation -> if (observation.terminalReason != null) evidenceState.revoke(); enqueue { observePath(observation) } }
            publish()
        }.onFailure { enterPlatformTerminal(
            "source recovery start failed: ${it.javaClass.simpleName}") }
    }
    fun attachMedia(value: StandardSourceMediaAttachment) = enqueue {
        if (stopped || attachment != null) return@enqueue
        attachment = value
        binding?.takeIf { it.recoverySession != null }?.let(mediaOwner::beginMedia)
    }
    /** Requests a capture-geometry replacement inside the existing authenticated binding. */
    fun reconfigureMedia(configuration: StandardSourceVideoConfiguration) =
        enqueue { mediaOwner.reconfigureMedia(configuration) }
    private fun acceptingResize(): Boolean =
        !platformTerminal && synchronized(stateLock) { accepting && !stopped }
    fun submitMedia(unit: StandardEncodedAccessUnit): Boolean = mediaOwner.submitMedia(unit)
    fun snapshot(): StandardSourceRecoverySnapshot = synchronized(stateLock) { published }
    fun evidenceSnapshot(): StandardSourceEvidenceSnapshot? = evidenceState.snapshot()
    fun stopAndDrain(timeoutMs: Long = 5_000): Boolean { evidenceState.revoke()
        if (synchronized(stateLock) { stopped }) {
            if (!executorDrained) executorDrained = executor.drainAndClose(timeoutMs)
            return executorDrained && residualSessions.drain(timeoutMs) && stopLocalSuccess
        }
        val initiate = synchronized(stateLock) {
            accepting = false
            if (stopStarted) false else { stopStarted = true; true }
        }
        if (initiate && runCatching { executor.execute {
            try { stopLocalSuccess = runCatching(::stopOnOwner).getOrElse {
                log("owner stop: $it"); false
            } } finally { stopCompletion.countDown() }
        } }.isFailure) { stopLocalSuccess = false; stopCompletion.countDown() }
        val completed = try { stopCompletion.await(timeoutMs, TimeUnit.MILLISECONDS) }
        catch (_: InterruptedException) { Thread.currentThread().interrupt(); false }
        if (completed && !executorDrained) executorDrained = executor.drainAndClose(timeoutMs)
        return completed && executorDrained && stopLocalSuccess && residualSessions.drain(timeoutMs)
    }
    override fun close() { check(stopAndDrain()) { "Standard recovery owner did not drain" } }
    private fun enqueue(action: () -> Unit) {
        val allowed = synchronized(stateLock) { accepting && !stopped }
        if (allowed) executor.execute {
            if (synchronized(stateLock) { accepting && !stopped }) action()
        }
    }
    private fun observePath(value: StandardSourcePathObservation) {
        if (value.terminalReason != null) return enterPlatformTerminal("source route drain failed")
        val previous = lastObservation
        if (value == previous) return
        lastObservation = value
        pathGeneration = standardSourceNextPositive(pathGeneration)
        val current = binding
        if (current?.recoverySession != null && standardSourceRouteInvalidated(current.route, previous, value)) {
            val failure = if (!standardSourceRouteAvailable(current.route, value)) {
                StandardSourceConnectionFailure.PathLost
            } else StandardSourceConnectionFailure.AddressChanged
            recoveryFailure = failure
            execute(runtime.connectionLost(current.recoverySession!!, failure), false)
        }
        val available = value.preferredAvailable || value.defaultAvailable ||
            current?.route?.kind == StandardSourceDialRouteKind.Loopback
        execute(runtime.pathChanged(pathGeneration, available, value.defaultAvailable), true)
    }
    private fun execute(
        effects: List<StandardSourceConnectionRecoveryEffect>,
        allowSameDiscovery: Boolean,
    ) {
        // A synchronous discovery result can cancel a timer from this same
        // batch. Install it before the result is sent back to the reducer.
        var refresh: Long? = null
        for (effect in effects) {
            if (stopped || platformTerminal) return
            when (effect) {
                is StandardSourceConnectionRecoveryEffect.RefreshDiscovery -> refresh = effect.generation
                is StandardSourceConnectionRecoveryEffect.WaitForPath -> Unit
                is StandardSourceConnectionRecoveryEffect.Dial -> dial(effect)
                is StandardSourceConnectionRecoveryEffect.CancelAttempt -> closeAttempt(effect.attempt)
                is StandardSourceConnectionRecoveryEffect.ArmTimer -> armTimer(effect)
                is StandardSourceConnectionRecoveryEffect.CancelTimer -> cancelTimer(effect.token)
                is StandardSourceConnectionRecoveryEffect.CloseSession -> closeSession(effect.session)
                is StandardSourceConnectionRecoveryEffect.Recovering -> publish()
                is StandardSourceConnectionRecoveryEffect.Connected -> connected(effect.session)
                is StandardSourceConnectionRecoveryEffect.Terminal -> terminal(effect.reason)
            }
        }
        if (!stopped && !platformTerminal) refresh?.let { refreshDiscovery(it, allowSameDiscovery) }
    }
    private fun refreshDiscovery(generation: Long, allowSame: Boolean) {
        val fingerprint = platform.discoveryFingerprint()
        if (!allowSame && suppressSameDiscovery && fingerprint == lastFailedDiscovery) return
        suppressSameDiscovery = false
        nextEndpointId = standardSourceNextPositive(nextEndpointId)
        endpoints.clear()
        endpoints[nextEndpointId] = fingerprint
        execute(runtime.endpointObserved(generation, nextEndpointId), true)
    }
    private fun failUnpublished(attempt: Long, failure: StandardSourceConnectionFailure) {
        // A missing route has no driver to report the failure. Suppress immediate
        // rediscovery of the same route until the retry timer permits it.
        lastFailedDiscovery = platform.discoveryFingerprint()
        suppressSameDiscovery = true
        execute(runtime.dialFailed(attempt, failure), false)
    }
    private fun dial(effect: StandardSourceConnectionRecoveryEffect.Dial) {
        val expected = endpoints[effect.endpoint]
        if (expected == null || expected != platform.discoveryFingerprint()) {
            failUnpublished(effect.attempt, StandardSourceConnectionFailure.AddressChanged)
            return
        }
        val route = platform.makeTransport(effect.defaultRoute) ?: run {
            failUnpublished(effect.attempt, StandardSourceConnectionFailure.NetworkUnreachable)
            return
        }
        when (standardSourceValidateUnpublishedRoute(route, residualSessions, SESSION_DRAIN_TIMEOUT_MS)) {
            true -> Unit
            false -> { failUnpublished(effect.attempt, StandardSourceConnectionFailure.AddressChanged); return }
            null -> { enterPlatformTerminal("route validation or rejected transport drain failed"); return } }
        val driver = try { createSession(route.transport) } catch (error: Throwable) { log("Standard source session creation failed: $error")
            if (!residualSessions.closeTransport(route.transport, SESSION_DRAIN_TIMEOUT_MS)) {
                enterPlatformTerminal("unused dial transport did not drain"); return
            }
            if (error is StandardSourceSessionIdentifierSpaceExhausted) {
                enterPlatformTerminal("source session identifier space exhausted"); return
            }
            execute(runtime.dialFailed(effect.attempt,
                StandardSourceConnectionFailure.ProtocolIncompatible), false)
            return
        }
        val initial = runCatching(driver::snapshot).getOrElse { error ->
            log("Standard source session snapshot failed: $error")
            if (!runCatching { driver.closeAndDrain(SESSION_DRAIN_TIMEOUT_MS) }.getOrDefault(false)) {
                residualSessions.retain(driver)
                enterPlatformTerminal("unpublished source session did not drain")
            } else execute(runtime.dialFailed(effect.attempt,
                StandardSourceConnectionFailure.ProtocolIncompatible), false)
            return
        }
        nextBindingToken = standardSourceNextPositive(nextBindingToken)
        val created = StandardSourceRecoveryBinding(
            nextBindingToken, effect.attempt, driver, route, evidenceState.admit(),
            sessionSnapshot = initial,
        )
        binding = created; syncEvidence()
        driver.onSnapshot = { snapshot -> if (snapshot.phase == StandardSourceSessionPhase.Failed || snapshot.phase == StandardSourceSessionPhase.Closed) evidenceState.revoke(created.evidenceAdmissionVersion); enqueue { sessionChanged(created, snapshot) } }
        driver.onKeyframeRequested = { enqueue {
            if (binding === created && created.configured) requestFreshKeyframe(created)
        } }
        driver.onPong = { sequence -> enqueue { pong(created, sequence) } }
        driver.onMediaSubmitted = { enqueue {
            val epoch = created.streamEpoch
            if (binding === created && created.configured && epoch != null &&
                created.sessionSnapshot.phase == StandardSourceSessionPhase.Streaming) {
                mediaProgress.progress(created.token, epoch)
                syncEvidence()
            }
        } }
        execute(runtime.dialStarted(effect.attempt), true)
        try { driver.start() } catch (error: Throwable) {
            failBinding(created, StandardSourceConnectionFailure.ProtocolIncompatible,
                error.message ?: "source session start failed")
        }
        publish()
    }
    private fun sessionChanged(current: StandardSourceRecoveryBinding, snapshot: StandardSourceSessionSnapshot) {
        if (binding !== current || current.intentionalClose) return
        current.sessionSnapshot = snapshot; syncEvidence()
        when (snapshot.phase) {
            StandardSourceSessionPhase.Ready -> {
                if (current.recoverySession != null) return
                if (!current.route.remainsCurrent()) return failBinding(
                    current, StandardSourceConnectionFailure.AddressChanged, "dial route changed")
                val peer = snapshot.peerId
                if (peer.isNullOrBlank() || (pinnedPeerId != null && pinnedPeerId != peer)) {
                    failBinding(current, StandardSourceConnectionFailure.AuthenticationRejected,
                        "recovery peer identity changed")
                    return
                }
                if (pinnedPeerId == null) pinnedPeerId = peer
                execute(runtime.dialSucceeded(current.attempt), true)
            }
            StandardSourceSessionPhase.Streaming -> {
                if (current.recoverySession != null && current.configured) {
                    if (!cancellationSlots.cancelFirstFrame()) return
                    if (!current.mediaWatchdogStarted) current.streamEpoch?.let {
                        current.mediaWatchdogStarted = true
                        mediaProgress.start(current, it)
                    }
                    publish()
                }
            }
            StandardSourceSessionPhase.Closed -> failBinding(
                current, snapshot.failureClass.toConnectionRecoveryFailure(),
                snapshot.failure ?: "source session closed",
            )
            StandardSourceSessionPhase.Failed -> failBinding(
                current, snapshot.failureClass.toConnectionRecoveryFailure(),
                snapshot.failure ?: "source session failed",
            )
            else -> publish()
        }
    }
    private fun failBinding(
        current: StandardSourceRecoveryBinding,
        failure: StandardSourceConnectionFailure,
        detail: String,
    ) {
        if (binding !== current || current.intentionalClose) return
        recoveryFailure = failure
        terminalDetail = detail
        if (current.recoverySession != null) {
            execute(runtime.connectionLost(current.recoverySession!!, failure), false)
        } else {
            detachAndClose(current)
            lastFailedDiscovery = platform.discoveryFingerprint()
            suppressSameDiscovery = failure !in setOf(
                StandardSourceConnectionFailure.AuthenticationRejected,
                StandardSourceConnectionFailure.ProtocolIncompatible,
                StandardSourceConnectionFailure.UserCancelled,
            )
            execute(runtime.dialFailed(current.attempt, failure), false)
        }
    }
    private fun connected(session: Long) {
        val current = binding ?: return
        if (current.attempt != session || current.recoverySession != null) return
        current.recoverySession = session; syncEvidence()
        terminalDetail = null; terminalReason = null; recoveryFailure = null
        scheduleHeartbeat(current)
        if (attachment != null) mediaOwner.beginMedia(current)
        publish()
    }
    private fun requestCurrentKeyframe() = mediaOwner.requestCurrentKeyframe()
    private fun requestFreshKeyframe(current: StandardSourceRecoveryBinding) =
        mediaOwner.requestFreshKeyframe(current)
    private fun scheduleHeartbeat(current: StandardSourceRecoveryBinding) {
        if (!cancellationSlots.cancelHeartbeat()) return
        cancellationSlots.heartbeatTask = executor.schedule(heartbeatIntervalMs) { sendHeartbeat(current) }
    }
    private fun sendHeartbeat(current: StandardSourceRecoveryBinding) {
        if (binding !== current || current.intentionalClose || current.recoverySession == null) return
        current.heartbeatSeq = standardSourceNextPositive(current.heartbeatSeq)
        val sequence = current.heartbeatSeq
        if (!current.driver.sendHeartbeat(sequence)) {
            failBinding(current, StandardSourceConnectionFailure.NetworkDown, "heartbeat send failed")
            return
        }
        current.pendingPong = sequence
        cancellationSlots.heartbeatDeadline = executor.schedule(heartbeatTimeoutMs) {
            if (binding === current && current.pendingPong == sequence &&
                current.recoverySession != null) {
                execute(runtime.heartbeatExpired(current.recoverySession!!), false)
            }
        }
    }
    private fun pong(current: StandardSourceRecoveryBinding, sequence: Long) {
        if (binding !== current || current.intentionalClose || current.pendingPong != sequence) return
        current.pendingPong = null
        if (!cancellationSlots.cancelHeartbeatDeadline()) return
        scheduleHeartbeat(current)
    }
    private fun closeAttempt(attempt: Long) {
        binding?.takeIf { it.attempt == attempt && it.recoverySession == null }?.let(::detachAndClose)
    }
    private fun closeSession(session: Long) {
        binding?.takeIf { it.recoverySession == session }?.let(::detachAndClose)
    }
    private fun detach(current: StandardSourceRecoveryBinding): Boolean {
        if (current.detached) return true
        evidenceState.revoke(current.evidenceAdmissionVersion); current.intentionalClose = true
        var failure: Throwable? = null
        fun attempt(label: String, action: () -> Unit) = runCatching(action).onFailure {
            log("$label: $it"); if (failure == null) failure = it
        }
        current.encoderGate?.cancel()
        current.encoderGate?.let { gate -> attempt("encoder cancel") {
            attachment?.cancelEncoder?.invoke(gate) } }
        attempt("media route detach") { mediaRoute.detach(current.token) }
        current.configured = false; syncEvidence()
        attempt("snapshot callback detach") { current.driver.onSnapshot = null }
        attempt("keyframe callback detach") { current.driver.onKeyframeRequested = null }
        attempt("pong callback detach") { current.driver.onPong = null }
        attempt("media callback detach") { current.driver.onMediaSubmitted = null }
        attempt("media watchdog stop") { mediaProgress.stop(current.token) }
        if (!cancellationSlots.cancelHeartbeat() && failure == null) failure = IllegalStateException("heartbeat stop")
        if (!cancellationSlots.cancelFirstFrame() && failure == null) failure = IllegalStateException("first-frame stop")
        if (!cancellationSlots.cancelResize() && failure == null) failure = IllegalStateException("resize stop")
        failure?.let {
            platformTerminal = true
            terminalDetail = "binding teardown failed: ${it.javaClass.simpleName}"
            publish(); return false
        }
        current.detached = true
        if (binding === current) binding = null
        publish()
        return true
    }
    private fun closeDetached(current: StandardSourceRecoveryBinding): Boolean {
        val drained = runCatching {
            check(current.driver.closeAndDrain(SESSION_DRAIN_TIMEOUT_MS)) {
                "source session worker did not drain"
            }
            true
        }.getOrElse { error ->
            val previous = current.sessionSnapshot.failure?.takeIf { value -> value.isNotBlank() }
            val safeMessage = error.message?.filter { it.isLetter() || it == ' ' || it == '_' || it == '-' }
                ?.take(96)?.ifBlank { "none" } ?: "none"
            val category = when {
                error is IllegalStateException && safeMessage.contains("worker", ignoreCase = true) -> "worker"
                error is IllegalStateException -> "state"
                else -> "cleanup"
            }
            val cause = error.cause?.javaClass?.simpleName ?: "none"
            log("source session drain exception class=${error.javaClass.simpleName} " +
                "category=$category message=$safeMessage cause=$cause")
            val drain = "source session drain failed: ${error.javaClass.simpleName}"
            val detail = if (previous == null) drain else "$previous; $drain"
            log(detail)
            residualSessions.retain(current.driver)
            enterPlatformTerminal(detail)
            false
        }
        return drained
    }
    private fun detachAndClose(current: StandardSourceRecoveryBinding): Boolean =
        detach(current) && closeDetached(current)
    private fun armTimer(effect: StandardSourceConnectionRecoveryEffect.ArmTimer) {
        timers[effect.token]?.let { task -> if (!cancellations.cancel("recovery timer", task) {
                if (timers[effect.token] === task) timers.remove(effect.token) }) return }
        timers[effect.token] = executor.schedule(effect.delayMs) {
            if (timers.remove(effect.token) != null) {
                execute(runtime.timerFired(effect.token), allowSameDiscovery = true)
            }
        }
    }
    private fun cancelTimer(token: Long) { timers[token]?.let { task ->
        cancellations.cancel("recovery timer", task) {
            if (timers[token] === task) timers.remove(token) }
    } }
    private fun terminal(reason: StandardSourceConnectionTerminal) {
        terminalReason = terminalReason ?: reason
        terminalDetail = terminalDetail ?: reason.name
        publish()
    }
    private fun enterPlatformTerminal(detail: String) { evidenceState.revoke()
        if (platformTerminal) return
        platformTerminal = true; terminalDetail = detail; val current = binding
        if (current != null && detach(current)) closeDetached(current)
        publish()
    }
    private fun cancellationFailed(label: String, error: Throwable) {
        log("$label cancellation: $error"); if (!platformTerminal) { platformTerminal = true
            terminalDetail = "$label cancellation failed: ${error.javaClass.simpleName}" }; evidenceState.revoke(); publish()
    }
    private fun publish() {
        val recovery = if (platformTerminal) null else runtime.snapshot()
        val current = binding
        val phase = when {
            platformTerminal || recovery!!.phase in setOf(5, 6) -> StandardSourceRecoveryPhase.Terminal
            current?.sessionSnapshot?.phase == StandardSourceSessionPhase.Streaming &&
                current.configured -> StandardSourceRecoveryPhase.Streaming
            current?.recoverySession != null -> StandardSourceRecoveryPhase.Ready
            started -> StandardSourceRecoveryPhase.Recovering
            else -> StandardSourceRecoveryPhase.Idle
        }
        val value = StandardSourceRecoverySnapshot(
            published.ownerInstance,
            phase,
            current?.sessionSnapshot,
            current?.recoverySession,
            current?.attempt,
            current?.streamEpoch,
            terminalDetail,
            terminalReason,
            recoveryFailure,
        )
        val deliver = synchronized(stateLock) {
            if (published == value) false else {
                published = value
                if (phase != StandardSourceRecoveryPhase.Terminal) true
                else if (!platformTerminal && terminalReason == null) false
                else if (terminalDelivered) false else { terminalDelivered = true; true }
            }
        }
        if (deliver) {
            val category = standardSourceRecoveryFailureCategory(
                current?.sessionSnapshot, recoveryFailure, terminalReason, terminalDetail)
            if (phase != lastLoggedPhase || category != lastLoggedFailure) {
                lastLoggedPhase = phase
                lastLoggedFailure = category
                log("source recovery phase=${phase.name} attempt=${current?.attempt ?: 0} " +
                    "failure=$category")
            }
            runCatching { onSnapshot?.invoke(value) }
        }
    }
    private fun stopOnOwner(): Boolean {
        if (stopped) return stopLocalSuccess
        synchronized(stateLock) { accepting = false }
        timers.toMap().forEach { (token, task) -> cancellations.cancel("recovery timer", task) {
            if (timers[token] === task) timers.remove(token) } }
        val current = binding
        val detached = current?.let(::detach) != false
        runCatching { platform.close() }.onFailure {
            log("platform drain: $it"); residualSessions.retain(platform::close)
        }
        runCatching { execute(runtime.userDisconnected(), true) }.onFailure {
            log("Rust terminal: $it")
        }
        current?.takeIf { !detached }?.let { retained -> residualSessions.retain {
            check(detachAndClose(retained)) { "retained binding did not drain" } } }
        val sessionDrained = current == null || detached && closeDetached(current)
        runCatching { mediaRoute.close() }.onFailure {
            log("media drain: $it"); residualSessions.retain(mediaRoute::close)
        }
        runCatching { mediaProgress.close() }.onFailure {
            log("media watchdog drain: $it"); residualSessions.retain(mediaProgress::close)
        }
        if (!sessionDrained) residualSessions.retain(runtime::close) else runCatching {
            runtime.close()
        }.onFailure { log("Rust free: $it"); residualSessions.retain(runtime::close) }
        synchronized(stateLock) {
            stopped = true
            published = published.copy(phase = StandardSourceRecoveryPhase.Terminal,
                detail = terminalDetail ?: "stopped")
        }
        return true
    }
    private fun syncEvidence() {
        val current = binding ?: return
        val value = if (!current.intentionalClose && current.recoverySession != null && current.streamEpoch != null &&
            current.configured && current.sessionSnapshot.phase == StandardSourceSessionPhase.Streaming &&
            mediaRoute.accepts(current.token)) StandardSourceRecoveryEvidenceBinding(current.evidenceAdmissionVersion, current.driver,
                current.recoverySession!!,
                current.sessionSnapshot.generation, current.streamEpoch!!, current.route.remainsCurrent, current.route.authority)
            else null
        evidenceState.publish(current.evidenceAdmissionVersion, value)
    }
    private companion object { const val SESSION_DRAIN_TIMEOUT_MS = 1_000L }
}
