import Foundation
import SuperconnectCore

extension MacReceiverTransportRuntime {
    func applyListenerOwned(_ event: PortableListenerLifecycleEvent) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed, let listenerRuntime else { return }
        do {
            let effects = try listenerRuntime.apply(event)
            listenerSnapshot = try listenerRuntime.snapshot()
            for effect in effects { executeListenerEffectOwned(effect) }
        } catch {
            failClosedOwned(.invariantViolation("listener reducer: \(error)"))
        }
    }

    func executeListenerEffectOwned(_ effect: PortableListenerLifecycleEffect) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        switch effect {
        case .startListener(let route, let endpointGeneration, let attemptID):
            MacPrivateReceiverDiagnosticLog.event(.listenerStartRequested)
            let macRoute = route.macReceiverTransport
            guard let binding = binding(for: macRoute) else {
                failClosedOwned(.invariantViolation("Rust requested an unconfigured listener route"))
                return
            }
            let request = ReceiverTransportListenerRequest(
                route: macRoute,
                endpointGeneration: endpointGeneration,
                attemptID: attemptID,
                binding: binding
            )
            socketDriver.startListener(
                request,
                callbacks: ReceiverTransportListenerCallbacks(
                    ready: { [weak self] request, port in
                        self?.listenerReadyOwned(request: request, port: port)
                    },
                    failed: { [weak self] request, message in
                        self?.listenerFailedOwned(request: request, message: message)
                    },
                    accepted: { [weak self] request, socket in
                        self?.socketAcceptedOwned(request: request, socket: socket)
                    }
                )
            )
        case .stopListener(let route, let attemptID):
            MacPrivateReceiverDiagnosticLog.event(.listenerStopRequested)
            socketDriver.stopListener(
                route: route.macReceiverTransport,
                attemptID: attemptID
            )
        case .armTimer(let route, let token, let delayMs):
            MacPrivateReceiverDiagnosticLog.event(.listenerRetryScheduled)
            let key = ReceiverTransportTimerKey.listener(
                route: route.macReceiverTransport,
                token: token
            )
            timerDriver.arm(key: key, delayMs: delayMs) { [weak self] in
                self?.applyListenerOwned(.timerFired(route: route, token: token))
            }
        case .cancelTimer(let route, let token):
            timerDriver.cancel(key: .listener(route: route.macReceiverTransport, token: token))
        case .status(let update):
            callbacks.onEvent(.listenerStatus(update))
        }
    }

    func listenerReadyOwned(request: ReceiverTransportListenerRequest, port: UInt16) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard listenerAttemptIsCurrent(request, phase: .binding) else { return }
        applyListenerOwned(.bindSucceeded(route: request.route.portable, attemptID: request.attemptID))
        guard !failedClosed, listenerAttemptIsCurrent(request, phase: .listening) else { return }
        callbacks.onEvent(.listenerReady(route: request.route, port: port))
    }

    func listenerFailedOwned(request: ReceiverTransportListenerRequest, message: String) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard listenerAttemptIsCurrent(request) else { return }
        applyListenerOwned(.bindFailed(route: request.route.portable, attemptID: request.attemptID))
        guard !failedClosed else { return }
        callbacks.onEvent(.listenerIssue(route: request.route, message: message))
    }

    func socketAcceptedOwned(
        request: ReceiverTransportListenerRequest,
        socket: ReceiverTransportSocket
    ) {
        dispatchPrecondition(condition: .onQueue(ownerQueue))
        guard !failedClosed, listenerAttemptIsCurrent(request, phase: .listening) else {
            socket.close()
            return
        }
        guard let owner = allocateOwnerOwned() else {
            socket.close()
            failClosedOwned(.identifierSpaceExhausted)
            return
        }
        let wireGeneration = MacReceiverWireGeneration(rawValue: owner.rawValue)!
        let ingress: ReceiverWireIngressDecoder?
        switch wireIngressMode {
        case .secureRaw, .compatibilityRaw:
            ingress = nil
        case .legacyDecoded:
            ingress = ReceiverWireIngressDecoder(generation: wireGeneration)
        }
        let client = ReceiverTransportClientRecord(
            owner: owner,
            route: request.route,
            socket: socket,
            wireGeneration: wireGeneration,
            wireIngress: ingress
        )
        clients[owner] = client
        guard applyAdmissionOwned(.accepted(owner: owner.portable)), clients[owner] != nil else {
            if !client.closing { client.closing = true; client.socket.close() }
            clients.removeValue(forKey: owner)
            return
        }
        client.wireIngressAnnounced = true
        callbacks.onEvent(.wireIngressOpened(owner: owner, generation: wireGeneration))
        callbacks.onEvent(.pendingClientAccepted(owner: owner, route: request.route))
        client.socket.start(callbacks: ReceiverTransportSocketCallbacks(
            ready: { [weak self] in self?.clientReadyOwned(owner: owner) },
            received: { [weak self] data in self?.clientReceivedOwned(owner: owner, data: data) },
            closed: { [weak self] message in
                self?.clientClosedOwned(owner: owner, message: message)
            }
        ))
    }

    func listenerAttemptIsCurrent(
        _ request: ReceiverTransportListenerRequest,
        phase: PortableListenerPhase? = nil
    ) -> Bool {
        let snapshot = request.route == .wired ? listenerSnapshot.wired : listenerSnapshot.wireless
        return snapshot.attemptID == request.attemptID
            && snapshot.endpointGeneration == request.endpointGeneration
            && (phase == nil || snapshot.phase == phase)
    }

    func binding(for route: MacReceiverTransportRoute) -> MacReceiverListenerConfiguration? {
        switch route {
        case .wired: configuration.wired
        case .wireless: configuration.wireless
        }
    }
}
