import Foundation
import UIKit

@available(iOS 27.0, *)
extension IPadLiveSourceComposition {
    func startConnectionRecovery() -> Bool {
        do {
            let owner = try IPadSourceConnectionRecoveryOwner(firstRequestID: 1)
            connectionRecovery = owner
            try executeConnectionRecovery(owner.start())
            if let available = discovery.pathAvailability {
                pathAvailabilityChanged(available)
            } else {
                discovery.start()
            }
            return true
        } catch {
            connectionRecovery = nil
            publish(.failed("无法启动通用连接恢复。"))
            return false
        }
    }

    func discoveryUpdated(_ receivers: [IPadDiscoveredReceiver]) {
        discoveredReceivers = receivers
        onReceiversChanged?()
        observeSelectedEndpoint()
    }

    func pathAvailabilityChanged(_ available: Bool) {
        guard let connectionRecovery else { return }
        pathGeneration = pathGeneration == UInt64.max ? 1 : pathGeneration + 1
        do {
            let effects = try connectionRecovery.pathChanged(
                generation: pathGeneration,
                available: available
            )
            try executeConnectionRecovery(effects)
            let refreshedDiscovery = effects.contains {
                if case .refreshDiscovery = $0 { return true }
                return false
            }
            if available && !refreshedDiscovery {
                observeSelectedEndpoint()
            }
        } catch {
            finishRecoveryTerminal(reason: 0)
        }
    }

    func observeSelectedEndpoint() {
        guard let selectedEndpoint,
              ipadosSourceShouldObserveEndpoint(
                  selectedEndpoint,
                  pathAvailable: discovery.pathAvailability,
                  discoveredEndpoints: discoveredReceivers.map { $0.endpoint }
              ),
              let connectionRecovery,
              let generation = recoveryDiscoveryGeneration else { return }
        do {
            try executeConnectionRecovery(connectionRecovery.endpointObserved(
                generation: generation,
                endpoint: selectedEndpointID
            ))
        } catch {
            finishRecoveryTerminal(reason: 0)
        }
    }

    func executeConnectionRecovery(
        _ effects: [IPadSourceConnectionRecoveryEffect]
    ) throws {
        for effect in effects {
            guard let connectionRecovery else { return }
            switch effect {
            case .refreshDiscovery(let generation):
                recoveryDiscoveryGeneration = generation
                discovery.start()
                observeSelectedEndpoint()
            case .waitForPath:
                publish(.connecting)
            case .dial(let attempt, let endpoint, _):
                guard endpoint == selectedEndpointID else {
                    try executeConnectionRecovery(connectionRecovery.dialFailed(
                        attempt: attempt,
                        failure: .addressChanged
                    ))
                    continue
                }
                openSession(attempt: attempt)
            case .cancelAttempt(let attempt):
                guard recoveryAttempt == attempt else { continue }
                recoveryAttempt = nil
                detachCurrentSession()
            case .armTimer(let token, _, let delayMS):
                armRecoveryTimer(token: token, delayMS: delayMS)
            case .cancelTimer(let token):
                recoveryTimers.removeValue(forKey: token)?.cancel()
            case .closeSession(let value):
                guard recoverySession == value else { continue }
                recoverySession = nil
                detachCurrentSession()
            case .recovering:
                publish(.connecting)
            case .connected(let value):
                recoveryAttempt = nil
                recoverySession = value
            case .terminal(let reason):
                finishRecoveryTerminal(reason: reason)
                return
            }
        }
    }

    func openSession(attempt: UInt64) {
        guard recoveryAttempt == nil,
              session == nil,
              let endpoint = selectedEndpoint,
              let connectionRecovery else { return }
        recoveryAttempt = attempt
        do {
            try executeConnectionRecovery(connectionRecovery.dialStarted(attempt: attempt))
        } catch {
            finishRecoveryTerminal(reason: 0)
            return
        }

        let dimensions = sourceDimensions()
        let secureStore = self.secureStore
        let deviceName = UIDevice.current.name
        Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let localPeerID = try secureStore.stablePeerID()
                let createdTransport = IPadLocalNetworkTransport(endpoint: endpoint)
                let createdSession = try IPadSourceSession(
                    transport: createdTransport,
                    secureStore: secureStore,
                    localPeerID: localPeerID,
                    deviceName: deviceName,
                    videoConfig: dimensions.videoConfig
                )
                await MainActor.run {
                    self?.installSession(
                        createdSession,
                        transport: createdTransport,
                        dimensions: dimensions,
                        attempt: attempt
                    )
                }
            } catch {
                await MainActor.run {
                    self?.dialConstructionFailed(attempt: attempt)
                }
            }
        }
    }

    func installSession(
        _ createdSession: IPadSourceSession,
        transport createdTransport: IPadLocalNetworkTransport,
        dimensions: (
            width: Int32,
            height: Int32,
            refreshRate: Int32,
            videoConfig: IPadVideoConfig
        ),
        attempt: UInt64
    ) {
        guard recoveryAttempt == attempt,
              session == nil,
              connectionRecovery != nil else {
            Task.detached(priority: .userInitiated) {
                createdSession.close()
                createdTransport.cancel()
            }
            return
        }

        let createdCapture = capture ?? IPadSourceCaptureOwner(
            width: dimensions.width,
            height: dimensions.height,
            frameRate: dimensions.refreshRate
        )
        createdSession.onState = { [weak self, weak createdSession] value in
            Task { @MainActor [weak self, weak createdSession] in
                guard let self, let createdSession else { return }
                self.sourceState(value, owner: createdSession, attempt: attempt)
            }
        }
        createdSession.onMediaReady = { [weak self, weak createdSession] in
            Task { @MainActor [weak self, weak createdSession] in
                guard let self, let createdSession, self.session === createdSession else { return }
                self.startCaptureIfAuthorized()
            }
        }
        createdSession.onKeyframeRequested = { [weak createdCapture] _ in
            createdCapture?.requestKeyframe()
        }
        createdSession.onTerminal = { [weak self, weak createdSession] in
            Task { @MainActor [weak self, weak createdSession] in
                guard let self, let createdSession else { return }
                self.sourceTerminated(owner: createdSession, attempt: attempt)
            }
        }
        createdCapture.onEncodedUnit = { [weak createdSession] unit in
            _ = createdSession?.sendVideo(
                unit.accessUnit,
                keyframe: unit.isKeyframe,
                captureTimeMS: unit.captureTimeMS
            )
        }
        createdCapture.onError = { [weak self, weak createdCapture] error in
            Task { @MainActor [weak self, weak createdCapture] in
                guard let self, let createdCapture, self.capture === createdCapture else { return }
                self.captureFailed(error)
            }
        }
        createdCapture.onCancel = { [weak self, weak createdCapture] in
            Task { @MainActor [weak self, weak createdCapture] in
                guard let self, let createdCapture, self.capture === createdCapture else { return }
                self.stop()
            }
        }
        transport = createdTransport
        session = createdSession
        capture = createdCapture
        Task.detached(priority: .userInitiated) { createdSession.start() }
    }

    func dialConstructionFailed(attempt: UInt64) {
        guard recoveryAttempt == attempt, let connectionRecovery else { return }
        recoveryAttempt = nil
        do {
            try executeConnectionRecovery(connectionRecovery.dialFailed(
                attempt: attempt,
                failure: .networkUnreachable
            ))
        } catch {
            finishRecoveryTerminal(reason: 0)
        }
    }

    func sourceState(
        _ value: IPadSourceSessionState,
        owner: IPadSourceSession,
        attempt: UInt64
    ) {
        guard session === owner else { return }
        if recoveryAttempt == attempt {
            switch value {
            case .authenticating, .negotiating, .ready, .streaming:
                do {
                    try executeConnectionRecovery(
                        connectionRecovery?.dialSucceeded(attempt: attempt) ?? []
                    )
                } catch {
                    finishRecoveryTerminal(reason: 0)
                    return
                }
            default:
                break
            }
        }
        publish(value)
    }

    func sourceTerminated(owner: IPadSourceSession, attempt: UInt64) {
        guard session === owner else { return }
        let failure = owner.connectionFailureForRecovery
        session = nil
        let oldTransport = transport
        transport = nil
        Task.detached(priority: .userInitiated) { oldTransport?.cancel() }

        if let failure, let connectionRecovery {
            do {
                if let recoverySession {
                    self.recoverySession = nil
                    try executeConnectionRecovery(connectionRecovery.connectionLost(
                        session: recoverySession,
                        failure: failure
                    ))
                } else if recoveryAttempt == attempt {
                    recoveryAttempt = nil
                    try executeConnectionRecovery(connectionRecovery.dialFailed(
                        attempt: attempt,
                        failure: failure
                    ))
                }
                return
            } catch {
                finishRecoveryTerminal(reason: 0)
                return
            }
        }
        finishSourceOperation()
    }

    func detachCurrentSession() {
        let oldSession = session
        let oldTransport = transport
        session = nil
        transport = nil
        Task.detached(priority: .userInitiated) {
            oldSession?.close()
            oldTransport?.cancel()
        }
    }

    func armRecoveryTimer(token: UInt64, delayMS: UInt64) {
        guard token != 0, recoveryTimers[token] == nil else { return }
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in self?.recoveryTimerFired(token) }
        }
        recoveryTimers[token] = item
        DispatchQueue.global(qos: .userInitiated).asyncAfter(
            deadline: .now() + .milliseconds(Int(min(delayMS, 120_000))),
            execute: item
        )
    }

    func recoveryTimerFired(_ token: UInt64) {
        guard recoveryTimers.removeValue(forKey: token) != nil,
              let connectionRecovery else { return }
        do {
            try executeConnectionRecovery(connectionRecovery.timerFired(token))
        } catch {
            finishRecoveryTerminal(reason: 0)
        }
    }

    func cancelRecoveryTimers() {
        recoveryTimers.values.forEach { $0.cancel() }
        recoveryTimers.removeAll(keepingCapacity: false)
    }

    func finishRecoveryTerminal(reason: UInt32) {
        let activeSession = session
        let activeTransport = transport
        connectionRecovery = nil
        recoveryDiscoveryGeneration = nil
        recoveryAttempt = nil
        recoverySession = nil
        cancelRecoveryTimers()
        session = nil
        transport = nil
        capture?.terminal()
        capture = nil
        captureRequested = false
        captureStarted = false
        selectedEndpoint = nil
        Task.detached(priority: .userInitiated) {
            activeSession?.close()
            activeTransport?.cancel()
        }
        publish(.failed("连接恢复已终止（\(reason)）。"))
        onFinished?()
    }

    func finishSourceOperation() {
        if let connectionRecovery {
            _ = try? connectionRecovery.userDisconnected()
        }
        connectionRecovery = nil
        recoveryDiscoveryGeneration = nil
        recoveryAttempt = nil
        recoverySession = nil
        cancelRecoveryTimers()
        capture?.terminal()
        capture = nil
        captureRequested = false
        captureStarted = false
        selectedEndpoint = nil
        onFinished?()
    }
}
