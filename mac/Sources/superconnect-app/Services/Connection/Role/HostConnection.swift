import Combine
import Foundation
import SuperconnectCore
import SuperconnectMacPlatform
import SuperconnectProducer
final class HostConnection: ConnectionEngine, @unchecked Sendable {
    let stateSubject = CurrentValueSubject<ConnectionState, Never>(.idle)
    let primaryDisplaySubject = CurrentValueSubject<PrimaryDisplayActivationState, Never>(.inactive)
    private let projectionSessionSubject = PassthroughSubject<ProjectionSessionCommit, Never>()
    let displayGraph: DisplayGraphMutationCoordinator
    let displayGraphParticipant: DisplayGraphMutationCoordinator.Participant
    let resourceDrainBarrier: HostResourceDrainBarrier
    var statePublisher: AnyPublisher<ConnectionState, Never> { stateSubject.eraseToAnyPublisher() }
    var telemetryPublisher: AnyPublisher<SessionTelemetry, Never>? { telemetryRuntime.publisher }
    var primaryDisplayPublisher: AnyPublisher<PrimaryDisplayActivationState, Never>? {
        primaryDisplaySubject.eraseToAnyPublisher()
    }
    var projectionSessionPublisher: AnyPublisher<ProjectionSessionCommit, Never>? {
        projectionSessionSubject.eraseToAnyPublisher()
    }
    var hasPendingPrimaryDisplayRestore: Bool { lifeQ.sync { sourcePipeline.hasPendingPrimaryDisplayRestore } }
    let lifeQ: DispatchQueue
    let sessionRuntime: HostSessionRuntime
    let sourcePipeline: HostSourcePipeline
    let telemetryRuntime: HostTelemetryRuntime
    let recoveryRuntime: HostConnectionRecoveryRuntime
    private let retryClock: RetryClock
    private let sessionOpenProbe: ((String, UInt16, ProjectionIntent) -> Void)?
    let opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease?
    private var bitrateMbps = 50
    private var pairingToken: String?
    private var avoidVirtualInterfaces = false
    var lowLatencyEnabled = false
    var projectionIntent = ProjectionIntent()
    var projectionRequestRevision: UInt64 = 0
    let projectionRevisionLock = NSLock()
    var lastIssuedProjectionRevision: UInt64 = 0
    var primaryDisplayEnabled = false
    private var reopenTunnel: (() async -> TunnelReopenResult)?
    private var host = "127.0.0.1"
    private var port: UInt16 = 8888
    var running = false
    var currentProjectionSessionCommit: ProjectionSessionCommit?
    var generation = 0 {
        didSet { currentProjectionSessionCommit = nil }
    }
    var guardRetained = false
    private var triedDefaultRoute = false
    private var consecutiveTimeouts = 0
    private let maxConsecutiveTimeouts = 3
    init(
        pairingRuntime: MacPairingRuntimeContext,
        retryClock: RetryClock = SystemRetryClock(),
        connectionPathObserverFactory: @escaping ConnectionPathObserverFactory = { NWConnectionPathObserver() },
        sessionOpenProbe: ((String, UInt16, ProjectionIntent) -> Void)? = nil,
        opticalEvidenceSessionLease: MacOpticalEvidenceSessionLease? = nil,
        primaryDisplayDriver: OptionalPrimaryDisplayDriver = OptionalPrimaryDisplayDriver(),
        displayGraph: DisplayGraphMutationCoordinator = DisplayGraphMutationCoordinator(),
        commercialDirectionAdmission: MacCommercialDirectionAdmission = .legacyAllDevice
    ) {
        let queue = DispatchQueue(label: "superconnect.host.life")
        let displayGraphParticipant = displayGraph.makeParticipant {
            work in queue.async(execute: work)
        }
        let resourceDrainBarrier = HostResourceDrainBarrier()
        let lock = NSLock()
        let configuration = MacSourceConfigurationResolver(maxFps: 120)
        let telemetry = HostTelemetryRuntime(frameLock: lock)
        self.lifeQ = queue
        self.displayGraph = displayGraph
        self.displayGraphParticipant = displayGraphParticipant
        self.resourceDrainBarrier = resourceDrainBarrier
        self.retryClock = retryClock
        self.sessionOpenProbe = sessionOpenProbe
        self.opticalEvidenceSessionLease = opticalEvidenceSessionLease
        self.telemetryRuntime = telemetry
        self.sessionRuntime = HostSessionRuntime(lifeQ: queue, pairingRuntime: pairingRuntime,
                                                 commercialDirectionAdmission: commercialDirectionAdmission)
        self.sourcePipeline = HostSourcePipeline(
            lifeQ: queue, frameLock: lock, sourceConfiguration: configuration,
            telemetry: telemetry, primaryDisplayDriver: primaryDisplayDriver,
            displayGraphParticipant: displayGraphParticipant,
            resourceDrainBarrier: resourceDrainBarrier)
        self.recoveryRuntime = HostConnectionRecoveryRuntime(
            retryClock: retryClock, pathObserverFactory: connectionPathObserverFactory)
        sourcePipeline.configure(hooks: HostSourcePipeline.Hooks(
            isCurrentGeneration: { [weak self] in self?.isCurrent($0) == true },
            retry: { [weak self] in self?.retry(generation: $0) },
            connected: { [weak self] in self?.markConnected() },
            state: { [weak self] in self?.stateSubject.send($0) },
            primaryDisplay: { [weak self] in self?.primaryDisplaySubject.send($0) },
            diag: { HostConnectionDiagnostics.write($0) },
            opticalEvidenceTerminal: { [weak self] reason in
                self?.failOpticalEvidenceSession(reason)
            }))
        recoveryRuntime.configure(hooks: HostConnectionRecoveryRuntime.Hooks(
            dispatchLife: { [weak self] work in self?.lifeQ.async(execute: work) },
            openSession: { [weak self] in self?.openRecoveredSession($0, attempt: $1, route: $2) },
            cancelAttempt: { [weak self] in self?.cancelRecoveredAttempt($0) },
            closeSession: { [weak self] in self?.closeRecoveredSession() },
            recovering: { [weak self] in self?.showRecovering($0) },
            connected: { [weak self] in self?.completeRecoveredConnection() },
            terminal: { [weak self] in self?.finishRecovery($0, override: $1) },
            diag: { HostConnectionDiagnostics.write($0) }))
    }
    func start(over target: TunnelTarget) {
        guard case let .dial(host, port) = target else {
            diag("HostConnection got non-dial target \(target) — refusing (host can only dial)")
            stateSubject.send(.failed(.tunnelFailed))
            return
        }
        lifeQ.async {
            self.host = host
            self.port = port
            let current = self.beginConnection()
            self.openSession(generation: current)
        }
    }
    func startRecovering(with source: ConnectionRecoverySource) -> Bool {
        if let lease = opticalEvidenceSessionLease,
           lease.snapshot() != .awaitingHandshake {
            lifeQ.async { self.terminateOpticalEvidenceForTransition(.recovery) }
            return true
        }
        lifeQ.async { [weak self] in
            guard let self else { return }
            _ = self.beginConnection()
            do { try self.recoveryRuntime.start(source: source) }
            catch {
                self.diag("connection recovery initialization failed: \(error)")
                self.running = false
                self.stateSubject.send(.failed(.connectionFailed))
            }
        }
        return true
    }
    private func beginConnection() -> Int {
        running = true
        generation += 1
        consecutiveTimeouts = 0
        triedDefaultRoute = false
        telemetryRuntime.begin(bitrateMbps: bitrateMbps)
        stateSubject.send(.connecting)
        armOpticalEvidenceExpirationIfNeeded()
        if sessionOpenProbe == nil {
            if !guardRetained {
                DisplayModeGuard.shared.retain()
                guardRetained = true
            }
            startTelemetryTimer()
        }
        return generation
    }
    func disconnect() {
        let done = DispatchSemaphore(value: 0)
        disconnectAsync { _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)
    }
    func setPairingToken(_ token: String?) { lifeQ.async { self.pairingToken = token } }
    func setAvoidVirtualInterfaces(_ avoid: Bool) { lifeQ.async { self.avoidVirtualInterfaces = avoid } }
    func setLowLatencyEnabled(_ enabled: Bool) {
        lifeQ.async {
            self.lowLatencyEnabled = enabled
        }
    }
    func setTunnelReopen(_ reopen: (() async -> TunnelReopenResult)?) {
        lifeQ.async { self.reopenTunnel = reopen }
    }
    func setBitrate(_ mbps: Int) {
        let value = max(10, min(100, mbps))
        lifeQ.async {
            self.bitrateMbps = value
            self.telemetryRuntime.setBitrate(value)
            self.sourcePipeline.setBitrate(value)
            self.diag("setBitrate \(value)Mbps applied")
        }
    }
    func wakeReconnect() {
        lifeQ.async {
            guard self.running else { return }
            if self.terminateOpticalEvidenceForTransition(.wakeReconnect) { return }
            self.diag("system wake → forcing reconnect (rebuild display + capture)")
            self.consecutiveTimeouts = 0
            if self.recoveryRuntime.heartbeatExpired() { return }
            self.retry(generation: self.generation)
        }
    }
    private func openSession(generation expected: Int) {
        guard isCurrent(expected) else { return }
        if !registerOpticalEvidenceSessionOpen(generation: expected) { return }
        if let sessionOpenProbe {
            sessionOpenProbe(host, port, projectionIntent)
            return
        }
        sourcePipeline.beginSession()
        telemetryRuntime.markSessionAttemptStarted()
        let config = HostSessionConfiguration(
            generation: expected, projectionRequestRevision: projectionRequestRevision,
            host: host, port: port,
            avoidVirtualInterfaces: avoidVirtualInterfaces,
            lowLatencyEnabled: lowLatencyEnabled, pairingToken: pairingToken,
            projectionIntent: projectionIntent)
        sessionRuntime.open(config, hooks: sessionHooks)
    }
    private var sessionHooks: HostSessionRuntime.Hooks {
        HostSessionRuntime.Hooks(
            isCurrent: { [weak self] generation, session in
                self?.isCurrent(generation, session: session) == true
            },
            connected: { [weak self] in
                self?.sessionConnected(
                    $0, generation: $1, requestRevision: $2, committedIntent: $3
                )
            },
            capsUpdated: { [weak self] in self?.capsUpdated($0, generation: $1) },
            input: { [weak self] data, policy, generation in
                self?.telemetryRuntime.recordInput()
                self?.sourcePipeline.handleInput(data, policy: policy, generation: generation)
            },
            inputReset: { [weak self] in self?.sourcePipeline.releaseInput(reason: $0, generation: $1) },
            text: { [weak self] in self?.sourcePipeline.handleText($0, policy: $1, generation: $2) },
            keyframeRequested: { [weak self] in self?.sourcePipeline.requestKeyframe(reason: $0) },
            probeAcknowledged: { [weak self] in self?.sourcePipeline.handleProbeAck($0) },
            optionalVideoUnavailable: { [weak self] in self?.sourcePipeline.handleOptionalVideoUnavailable() },
            anchorAccepted: { [weak self] in self?.sourcePipeline.handleAnchorAccepted(epoch: $0, sourceFrameID: $1) },
            recoveryAccepted: { [weak self] in self?.sourcePipeline.handleRecoveryAccepted($0) },
            recoveryOutput: { [weak self] in self?.sourcePipeline.handleRecoveryOutput($0) },
            rtt: { [weak self] rtt, generation, session in
                guard self?.isCurrent(generation, session: session) == true else { return }
                self?.telemetryRuntime.setRTT(rtt)
            },
            receiverProgress: { [weak self] progress, now, generation, session in
                guard self?.isCurrent(generation, session: session) == true else { return }
                self?.telemetryRuntime.consumeReceiverProgress(progress, now: now)
                self?.diag("receiver progress session=\(progress.sessionGeneration) decoder=\(progress.decoderGeneration) complete/submit/output/render=\(progress.receiverComplete)/\(progress.decoderSubmitted)/\(progress.decoderOutput)/\(progress.renderCalled)")
            },
            failed: { [weak self] in self?.sessionFailed($0, generation: $1) },
            closed: { [weak self] in self?.sessionClosed(generation: $0) })
    }
    private func sessionConnected(
        _ session: Session,
        generation expected: Int,
        requestRevision: UInt64,
        committedIntent: ProjectionIntent
    ) {
        guard isCurrent(expected, session: session) else { return }
        guard authorizeOpticalEvidenceIfRequested(session: session, generation: expected) else { return }
        let commit = ProjectionSessionCommit(
            requestRevision: requestRevision,
            sessionGeneration: expected,
            intent: committedIntent,
            displayGraphEpoch: displayGraph.currentEpoch
        )
        currentProjectionSessionCommit = commit
        projectionSessionSubject.send(commit)
        consecutiveTimeouts = 0
        telemetryRuntime.markAuthenticated()
        telemetryRuntime.setPeer(name: session.peerDeviceName, peerID: session.peerId)
        if opticalEvidenceSessionLease == nil {
            diag("handshake done host=\(host) peerId=\(session.peerId ?? "<nil>") name=\(session.peerDeviceName ?? "<nil>")")
        } else {
            diag("optical evidence handshake done generation=\(expected)")
        }
        if recoveryRuntime.dialSucceeded() { return }
        buildPipeline(caps: session.peerCaps, generation: expected)
    }
    private func capsUpdated(_ caps: [String: Any]?, generation expected: Int) {
        guard isCurrent(expected) else { return }
        diag("onCapsUpdate fired: \(caps?["screenWidth"] ?? "?")x\(caps?["screenHeight"] ?? "?")")
        sourcePipeline.reconfigure(pipelineContext(generation: expected), caps: caps)
    }
    private func buildPipeline(caps: [String: Any]?, generation expected: Int) {
        guard isCurrent(expected), sessionRuntime.session != nil,
              sessionRuntime.transport != nil else { return }
        sourcePipeline.build(pipelineContext(generation: expected), caps: caps)
    }
    private func pipelineContext(generation expected: Int) -> HostSourcePipelineContext {
        let media = HostMediaSessionContext(
            generation: expected, host: host,
            avoidVirtualInterfaces: avoidVirtualInterfaces,
            lowLatencyEnabled: lowLatencyEnabled, bitrateMbps: bitrateMbps,
            session: sessionRuntime.session!, transport: sessionRuntime.transport!,
            opticalEvidenceSessionLease: opticalEvidenceSessionLease)
        return HostSourcePipelineContext(
            media: media, projectionIntent: projectionIntent)
    }

    private func sessionFailed(_ message: String, generation expected: Int) {
        guard isCurrent(expected) else { return }
        if terminateOpticalEvidenceForTransition(.recovery) { return }
        if recoveryRuntime.connectionFailed(message: message) { return }
        if message.contains("pairing_rejected") {
            finishLegacySession(.pairingRejected, state: .failed(.pairingRejected)); return
        }
        if message.contains("session_busy") {
            finishLegacySession(.alreadyConnectedElsewhere,
                                state: .blocked(.alreadyConnectedElsewhere)); return
        }
        if message.contains("auth_failed") || message.contains("auth_required") {
            finishLegacySession(.authFailed, state: .failed(.authFailed)); return
        }
        if message.contains("commercial_direction_unauthorized") {
            finishLegacySession(.commercialDirectionUnavailable, state: .failed(.commercialDirectionUnavailable)); return
        }
        if message.contains("connect timeout") {
            consecutiveTimeouts += 1
            if consecutiveTimeouts >= maxConsecutiveTimeouts {
                if avoidVirtualInterfaces && !triedDefaultRoute {
                    triedDefaultRoute = true
                    avoidVirtualInterfaces = false
                    consecutiveTimeouts = 0
                    diag("wireless physical route unreachable — retrying over default route; optional video remains off")
                    retry(generation: expected)
                    return
                }
                let error: AppError = (avoidVirtualInterfaces || triedDefaultRoute)
                    ? .wirelessUnreachable : .tunnelFailed
                finishLegacySession(error, state: .failed(error))
                return
            }
        }
        retry(generation: expected)
    }

    private func finishLegacySession(_ error: AppError, state: ConnectionState) {
        diag("session terminal: \(error)")
        generation += 1
        running = false
        destroyTerminalPipeline { [weak self] _ in self?.stateSubject.send(state) }
    }

    private func sessionClosed(generation expected: Int) {
        guard isCurrent(expected) else { return }
        if terminateOpticalEvidenceForTransition(.recovery) { return }
        if recoveryRuntime.connectionClosed() { return }
        retry(generation: expected)
    }

    func retry(generation expected: Int) {
        guard isCurrent(expected) else { return }
        if terminateOpticalEvidenceForTransition(.retry) { return }
        if recoveryRuntime.connectionClosed() { return }
        generation += 1
        let next = generation
        let resources = detachSessionPreservingDisplay()
        stateSubject.send(.connecting)
        stopOffQueue(producer: resources.producer, transport: resources.transport) {
            guard self.isCurrent(next) else { return }
            self.attemptTunnelReopen(generation: next, attempt: 0)
        }
    }

    private func attemptTunnelReopen(generation expected: Int, attempt: Int) {
        let delay = TunnelRetrySchedule.delay(attempt: attempt)
        let clock = retryClock
        let reopen = reopenTunnel
        Task { [weak self] in
            await clock.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            guard let reopen else {
                self.lifeQ.async {
                    guard self.isCurrent(expected) else { return }
                    self.openSession(generation: expected)
                }
                return
            }
            let result = await reopen()
            self.lifeQ.async { self.handleTunnelReopen(result, generation: expected, attempt: attempt) }
        }
    }

    private func handleTunnelReopen(
        _ result: TunnelReopenResult, generation expected: Int, attempt: Int
    ) {
        guard isCurrent(expected) else { return }
        switch result {
        case .ready(.dial(let newHost, let newPort)):
            host = newHost; port = newPort
            stateSubject.send(.connecting)
            openSession(generation: expected)
        case .ready(.listen):
            running = false; generation += 1
            destroyTerminalPipeline { [weak self] _ in
                self?.stateSubject.send(.failed(.tunnelFailed))
            }
        case .unavailable(let error) where error == .tunnelFailed:
            stateSubject.send(.waitingForDevice)
            attemptTunnelReopen(generation: expected, attempt: attempt + 1)
        case .unavailable(let error):
            running = false; generation += 1
            destroyTerminalPipeline { [weak self] _ in
                self?.stateSubject.send(.failed(error))
            }
        }
    }

    private func openRecoveredSession(
        _ target: TunnelTarget, attempt: UInt64, route: PortableConnectionRoute
    ) {
        guard running, recoveryRuntime.accepts(attempt) else { return }
        if let lease = opticalEvidenceSessionLease,
           lease.snapshot() != .awaitingHandshake {
            _ = terminateOpticalEvidenceForTransition(.recovery)
            return
        }
        guard case let .dial(newHost, newPort) = target else {
            recoveryRuntime.rejectInvalidTarget()
            return
        }
        generation += 1
        let resources = detachSessionPreservingDisplay()
        let next = generation
        stateSubject.send(.connecting)
        stopOffQueue(producer: resources.producer, transport: resources.transport) {
            guard self.isCurrent(next) else { return }
            self.host = newHost; self.port = newPort
            self.avoidVirtualInterfaces = self.recoveryRuntime.usesWirelessPath
                && route == .preferred
            self.openSession(generation: next)
        }
    }

    private func cancelRecoveredAttempt(_ attempt: UInt64) {
        guard recoveryRuntime.attemptID == attempt else { return }
        if terminateOpticalEvidenceForTransition(.recovery) { return }
        generation += 1
        let resources = detachSessionPreservingDisplay()
        stopOffQueue(producer: resources.producer, transport: resources.transport)
    }

    private func closeRecoveredSession() {
        if terminateOpticalEvidenceForTransition(.recovery) { return }
        generation += 1
        let resources = detachSessionPreservingDisplay()
        stopOffQueue(producer: resources.producer, transport: resources.transport)
    }

    private func completeRecoveredConnection() {
        guard running, sessionRuntime.session != nil else { return }
        if let lease = opticalEvidenceSessionLease,
           lease.snapshot() != .authorized(hostConnectionGeneration: generation) {
            _ = terminateOpticalEvidenceForTransition(.recovery)
            return
        }
        buildPipeline(caps: sessionRuntime.session?.peerCaps, generation: generation)
    }

    private func showRecovering(_ reason: PortableConnectionRecoveryReason) {
        stateSubject.send(reason == .pathUnavailable ? .waitingForDevice : .connecting)
    }

    private func finishRecovery(_ reason: PortableConnectionTerminalReason, override: AppError?) {
        opticalEvidenceSessionLease?.terminateForDisallowedTransition(.recovery)
        running = false
        generation += 1
        let error = override ?? recoveryError(for: reason)
        destroyTerminalPipeline { [weak self] _ in
            self?.stateSubject.send(
                error == .alreadyConnectedElsewhere ? .blocked(error) : .failed(error)
            )
        }
    }

    private func recoveryError(for reason: PortableConnectionTerminalReason) -> AppError {
        switch reason {
        case .authenticationRejected: return .authFailed
        case .recoveryWindowExpired:
            return recoveryRuntime.usesWirelessPath ? .wirelessUnreachable : .tunnelFailed
        case .protocolIncompatible, .identifierSpaceExhausted, .userCancelled:
            return .connectionFailed
        }
    }

    private func startTelemetryTimer() {
        telemetryRuntime.startTimer(hooks: HostTelemetryRuntime.TimerHooks(
            dispatchLife: { [weak self] work in self?.lifeQ.async(execute: work) },
            mediaSnapshot: { [weak sourcePipeline] in
                sourcePipeline?.consumeMediaTelemetry() ?? HostMediaTelemetrySnapshot()
            },
            adaptiveTick: { [weak sourcePipeline] in sourcePipeline?.adaptiveTick() },
            isHandshaked: { [weak sessionRuntime] in sessionRuntime?.handshaked == true },
            sendPing: { [weak sessionRuntime] in sessionRuntime?.sendPingIfHandshaked() },
            diag: { HostConnectionDiagnostics.write($0) }))
    }

    private func isCurrent(_ expected: Int) -> Bool {
        running && generation == expected
    }

    private func isCurrent(_ expected: Int, session: Session) -> Bool {
        isCurrent(expected) && sessionRuntime.session === session
    }

    private func markConnected() {
        telemetryRuntime.markSenderProducing()
        if stateSubject.value != .connected { stateSubject.send(.connected) }
    }

    private func diag(_ message: String) { HostConnectionDiagnostics.write(message) }
}
