import Foundation
import SuperconnectCore

/// One terminal, main-actor lifetime for the private Mac receiver product slice.
///
/// This type creates no AppKit window. Production receives one caller-owned `ReceiverVideoView` and
/// composes the existing connection, dependency, post-ready control and media-owner atoms around it.
@MainActor
public final class MacPrivateReceiverService {
    public private(set) var lifecycle: MacPrivateReceiverServiceLifecycle = .idle
    public internal(set) var presentation = MacPrivateReceiverDashboardPresentation.detached()
    /// Exact Rust-resolved input policy for the displayed owner. Nil means no intent binding or
    /// a legacy/view-only peer; adapters must not infer control from product capability bits.
    public internal(set) var negotiatedInputPolicy: CollaborationInputPolicy?
    public internal(set) var inputOwnershipState: PortableInputOwnershipState = .local
    public internal(set) var credentialRecovery: MacPrivateReceiverCredentialRecoveryOffer?
    /// Caller-owned inline surface. The service retains it but never creates or presents a window.
    public let videoView: ReceiverVideoView

    let callbacks: MacPrivateReceiverServiceCallbacks
    let bridge: MacPrivateReceiverServiceCallbackBridge
    let connection: any MacPrivateReceiverConnectionDriving
    private let mediaFactory: MacPrivateReceiverMediaRuntimeFactory
    private let decoderGenerations: MacPrivateReceiverDecoderGenerationSource
    let projection: PortableCapabilityProjection
    let presentationRuntime: MacPrivateReceiverPresentationRuntime
    let nowUS: () -> UInt64
    let pairSecretStore: any PairSecretStore
    let removePairSecret: (String) -> Bool
    let inputOwnership = PortableInputOwnershipRuntime()
    var inputOwnerContext: MacPrivateSessionControlWireContext?
    var inputLeaseGeneration: UInt64?
    var nextInputLeaseGeneration: UInt64 = 1
    var nextInputSequence: UInt64 = 1
    var pendingInputDriverRelease: (generation: UInt64, operationID: UInt64)?
    var pendingInputReset: (generation: UInt64, resetID: UInt64)?
    var records = [MacReceiverTransportOwnerID: MacPrivateReceiverServiceOwnerRecord]()
    var ownerOrder = [MacReceiverTransportOwnerID]()
    var activeContext: MacPrivateSessionControlWireContext?
    var foregroundContext: MacPrivateSessionControlWireContext?
    var emptyDetail: String?
    var progressRevision: UInt64 = 0
    var lastProgressFact: MacPrivateReceiverProgressFact?
    var pendingCachedCredentialFailure: MacPrivateReceiverCachedCredentialFailure?
    private var stopCompletions = [@MainActor () -> Void]()
    var applicationShutdownWorkTaken = false

    public convenience init(
        configuration: MacPrivateReceiverServiceConfiguration,
        pairSecretStore: any PairSecretStore,
        removePairSecret: @escaping (String) -> Bool,
        approval: @escaping MacPrivateReceiverServiceApproval,
        videoView: ReceiverVideoView,
        callbacks: MacPrivateReceiverServiceCallbacks = .init()
    ) throws {
        let approvalBridge = MacPrivateReceiverServiceApprovalBridge(approval: approval)
        let dependencies = try MacPrivateReceiverDependencyFactory.make(
            configuration: configuration.dependencies,
            pairSecretStore: pairSecretStore,
            approval: approvalBridge.request
        )
        try self.init(
            firstDecoderGeneration: configuration.firstDecoderGeneration,
            projection: configuration.dependencies.capability.projection,
            pairSecretStore: pairSecretStore,
            removePairSecret: removePairSecret,
            videoView: videoView,
            connectionFactory: .system(
                configuration: configuration.connection,
                dependencies: dependencies
            ),
            mediaFactory: .system(
                videoView: videoView,
                maxTrackedFrames: configuration.maxTrackedFrames
            ),
            callbacks: callbacks
        )
        approvalBridge.service = self
    }

    init(
        firstDecoderGeneration: MacPrivateReceiverDecoderGeneration,
        projection: PortableCapabilityProjection = .extend,
        pairSecretStore: any PairSecretStore = InMemoryPairSecretStore(),
        removePairSecret: ((String) -> Bool)? = nil,
        videoView: ReceiverVideoView,
        connectionFactory: MacPrivateReceiverConnectionRuntimeFactory,
        mediaFactory: MacPrivateReceiverMediaRuntimeFactory,
        callbacks: MacPrivateReceiverServiceCallbacks = .init(),
        nowUS: @escaping () -> UInt64 = {
            max(1, DispatchTime.now().uptimeNanoseconds / 1_000)
        },
        callbackEnqueue: MacPrivateReceiverServiceCallbackBridge.Enqueue? = nil
    ) throws {
        let bridge = callbackEnqueue.map(MacPrivateReceiverServiceCallbackBridge.init(enqueue:))
            ?? MacPrivateReceiverServiceCallbackBridge()
        self.videoView = videoView
        self.callbacks = callbacks
        self.bridge = bridge
        self.mediaFactory = mediaFactory
        self.decoderGenerations = MacPrivateReceiverDecoderGenerationSource(
            first: firstDecoderGeneration
        )
        self.projection = projection
        self.pairSecretStore = pairSecretStore
        self.removePairSecret = removePairSecret ?? { peer in
            pairSecretStore.remove(for: peer)
            return pairSecretStore.secret(for: peer) == nil
        }
        presentationRuntime = try MacPrivateReceiverPresentationRuntime(
            inputReturnSupported: true
        )
        self.nowUS = nowUS
        connection = try connectionFactory.build(.init(
            onEvent: bridge.connectionEvent,
            onAdmittedFrame: bridge.admittedFrame,
            onPostReadyControl: bridge.postReadyControl
        ))
        bridge.service = self
    }

    @discardableResult
    public func start() -> MacPrivateReceiverServiceCommandResult {
        switch lifecycle {
        case .idle:
            lifecycle = .running
            emit(.lifecycleChanged(.running))
            publishPresentation(force: true)
            connection.start()
            return .applied
        case .running:
            return .unchanged
        case .stopping, .stopped:
            return .terminal
        }
    }

    @discardableResult
    public func stop(
        completion: (@MainActor () -> Void)? = nil
    ) -> MacPrivateReceiverServiceCommandResult {
        if let completion { stopCompletions.append(completion) }
        switch lifecycle {
        case .idle:
            _ = invalidateCredentialRecovery()
            releaseAllOwners()
            finishStop()
            return .applied
        case .running:
            _ = invalidateCredentialRecovery()
            lifecycle = .stopping
            emit(.lifecycleChanged(.stopping))
            releaseAllOwners()
            connection.stop { [bridge] in bridge.connectionStopped() }
            return .applied
        case .stopping:
            return .unchanged
        case .stopped:
            drainStopCompletions()
            return .unchanged
        }
    }

    public func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration) {
        guard lifecycle == .running else { return }
        connection.wirelessEndpointAvailable(generation)
    }

    public func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration) {
        guard lifecycle == .running else { return }
        connection.wirelessEndpointChanged(generation)
    }

    public func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration) {
        guard lifecycle == .running else { return }
        connection.wirelessEndpointUnavailable(generation)
    }

    /// Refreshes counters after asynchronous decoder/render callbacks. Missing evidence stays
    /// unavailable, and the method never manufactures a Presented observation.
    @discardableResult
    public func refreshPresentation() -> MacPrivateReceiverDashboardPresentation {
        publishPresentation(force: false)
        return presentation
    }

    /// Takes terminal background transport work without widening private service ownership.
    public func takeApplicationShutdownWork() -> MacPrivateReceiverApplicationShutdownWork? {
        guard !applicationShutdownWorkTaken else { return nil }
        applicationShutdownWorkTaken = true
        switch lifecycle {
        case .idle:
            _ = invalidateCredentialRecovery()
            releaseAllOwners()
            finishStop()
            return nil
        case .running:
            _ = invalidateCredentialRecovery()
            lifecycle = .stopping
            emit(.lifecycleChanged(.stopping))
            let connection = self.connection
            let bridge = self.bridge
            let activePeers = ownerOrder.compactMap { owner -> MacPrivateSessionControlWireContext? in
                guard let record = records[owner],
                      record.sessionReady,
                      record.transportPhase == .active,
                      !record.releaseRequested else { return nil }
                return record.context
            }
            return MacPrivateReceiverApplicationShutdownWork {
                // Application quit is an explicit user stop. Give every ready/active authenticated
                // owner the same canonical Bye/write-completion path as the mirror Stop button
                // before closing the listener, so a non-displayed peer is not left to classify the
                // EOF as a retryable network failure. One shared deadline keeps multi-owner shutdown
                // bounded when any peer has already disappeared.
                let byeGroup = DispatchGroup()
                for peer in activePeers {
                    byeGroup.enter()
                    connection.sendPeerClose(context: peer) { _ in byeGroup.leave() }
                }
                _ = byeGroup.wait(timeout: .now() + 1.0)
                let stopped = DispatchSemaphore(value: 0)
                connection.stop { bridge.connectionStopped(); stopped.signal() }
                stopped.wait()
            }
        case .stopping, .stopped:
            return nil
        }
    }

    func receive(_ delivery: MacPrivateReceiverServiceDelivery) {
        if case .connectionStopped = delivery {
            guard lifecycle == .stopping else { return }
            releaseAllOwners()
            finishStop()
            return
        }
        if case .inputResetCompleted(let context, let remoteResetID, let result) = delivery {
            inputResetCompleted(
                context: context,
                remoteResetID: remoteResetID,
                result: result
            )
            return
        }
        guard lifecycle == .running else { return }
        switch delivery {
        case .connection(let event): receive(connectionEvent: event)
        case .admittedFrame(let frame): receive(admittedFrame: frame)
        case .postReadyControl(let control): receive(postReadyControl: control)
        case .keyframeRequestCompleted(let context, let result):
            keyframeRequestCompleted(context: context, result: result)
        case .inputResetCompleted(let context, let remoteResetID, let result):
            inputResetCompleted(
                context: context,
                remoteResetID: remoteResetID,
                result: result
            )
        case .connectionStopped: break
        }
    }
}

extension MacPrivateReceiverService {
    func receive(postReadyControl value: MacPrivateReceiverPostReadyControl) {
        guard let record = routeRecord(value.context) else { return }
        guard record.sessionReady else {
            rejectRouting(.sessionNotReady(value.context), release: value.context)
            return
        }
        guard !record.releaseRequested else {
            emit(.routingRejected(.ownerClosing(value.context)))
            return
        }
        switch MacPrivateReceiverHeartbeatControl.classify(
            flags: value.flags,
            payload: value.payload
        ) {
        case .ping(let sequence, let t0):
            connection.sendPong(
                context: value.context,
                sequence: sequence,
                t0: t0,
                completion: nil
            )
            return
        case .malformed:
            rejectRouting(.malformedHeartbeat, release: value.context)
            return
        case .notHeartbeat:
            break
        }
        let frame = MacReceiverWireFrame.control(flags: value.flags, payload: value.payload)
        switch record.classifier.classify(frame) {
        case .other(let tagged):
            emit(.otherControl(tagged))
        case .media(.failure(let failure)):
            emit(.mediaControlFailed(failure))
            markFailedAndRelease(failure.context)
        case .media(.success(let tagged)):
            let outcome = record.media.receive(tagged)
            apply(outcome, to: value.context)
            emit(.mediaControl(value.context, outcome))
        }
        publishPresentation(force: false)
    }

    func receive(admittedFrame value: MacPrivateReceiverAdmittedFrame) {
        guard let record = routeRecord(value.context) else { return }
        guard record.sessionReady else {
            rejectRouting(.sessionNotReady(value.context), release: value.context)
            return
        }
        guard !record.releaseRequested else {
            emit(.routingRejected(.ownerClosing(value.context)))
            return
        }
        switch value.frame {
        case .video:
            let outcome = record.media.receive(value)
            apply(outcome, to: value.context)
            emit(.mediaFrame(value.context, outcome))
            publishPresentation(force: false)
        case .input(let flags, let payload):
            receiveInput(context: value.context, flags: flags, payload: payload)
        case .control:
            rejectRouting(.invalidAdmittedFrame, release: value.context)
        }
    }

    func receiveInput(
        context: MacPrivateSessionControlWireContext,
        flags: UInt8,
        payload: Data
    ) {
        guard flags == 0 else {
            rejectRouting(.invalidInputFlags(flags), release: context)
            return
        }
        guard payload.count == InputCodec.recordSize else {
            rejectRouting(.invalidInputLength(payload.count), release: context)
            return
        }
        guard let event = InputCodec.decode(payload) else {
            rejectRouting(.invalidInputPayload, release: context)
            return
        }
        let tagged = MacPrivateReceiverInputFrame(context: context, event: event)
        applyDisplayed(.inputRemote(generation: context.sessionGeneration.rawValue), context: context)
        emit(.inputAccepted(tagged))
        callbacks.onInput(tagged)
        publishPresentation(force: false)
    }

    func openOwner(_ context: MacPrivateSessionControlWireContext) {
        if let current = records[context.owner] {
            guard current.context == context else {
                emit(.routingRejected(.staleContext(
                    current: current.context,
                    received: context
                )))
                return
            }
            return
        }
        let control = MacPrivateReceiverMediaControlDriver(context: context)
        let media = MacPrivateReceiverMediaOwnerRuntime(
            context: context,
            decoderGenerations: decoderGenerations,
            factory: mediaFactory,
            progressChanged: { [weak self] in self?.mediaProgressChanged(context) },
            nowUS: nowUS
        )
        records[context.owner] = .init(
            context: context,
            control: control,
            classifier: MacPrivateReceiverPostReadyControlClassifier(media: control),
            media: media
        )
        ownerOrder.append(context.owner)
        if activeContext == nil && foregroundContext == nil {
            foregroundContext = context
            progressRevision = 0
            lastProgressFact = nil
            applyDisplayed(.admissionAccepted(
                generation: context.sessionGeneration.rawValue
            ), context: context)
        }
        emptyDetail = nil
        emit(.mediaOwnerCreated(context))
    }

    func retireOwner(_ context: MacPrivateSessionControlWireContext) {
        guard let record = exactRecord(context) else { return }
        let wasDisplayed = displayedContext == context
        if inputOwnerContext == context {
            settleInputConnectionLossForOwner(context)
        }
        if wasDisplayed {
            videoView.flush()
            _ = presentationRuntime.apply(.sessionClosed(
                generation: context.sessionGeneration.rawValue
            ))
        }
        record.control.release()
        record.media.release()
        records[context.owner] = nil
        ownerOrder.removeAll { $0 == context.owner }
        if wasDisplayed { negotiatedInputPolicy = nil }
        if activeContext == context { activeContext = nil }
        if foregroundContext == context { foregroundContext = nextForegroundContext() }
        if records.isEmpty {
            emptyDetail = nil
        } else if wasDisplayed, let next = displayedContext {
            replayDisplayedOwner(next)
        }
        emit(.mediaOwnerReleased(context))
    }

    func markFailedAndRelease(_ context: MacPrivateSessionControlWireContext) {
        guard exactRecord(context) != nil else { return }
        applyDisplayed(.mediaFailed(
            generation: context.sessionGeneration.rawValue,
            reason: .decoderInputFailure
        ), context: context)
        requestRelease(context)
    }

    func rejectRouting(
        _ failure: MacPrivateReceiverServiceRoutingFailure,
        release context: MacPrivateSessionControlWireContext
    ) {
        emit(.routingRejected(failure))
        switch failure {
        case .invalidInputFlags, .invalidInputLength, .invalidInputPayload:
            applyDisplayed(.inputFailed(
                generation: context.sessionGeneration.rawValue
            ), context: context)
            requestRelease(context)
        case .malformedHeartbeat:
            requestRelease(context)
        default:
            markFailedAndRelease(context)
        }
        publishPresentation(force: false)
    }

    func routeRecord(
        _ context: MacPrivateSessionControlWireContext
    ) -> MacPrivateReceiverServiceOwnerRecord? {
        guard let current = records[context.owner] else {
            emit(.routingRejected(.ownerUnavailable(context)))
            return nil
        }
        guard current.context == context else {
            emit(.routingRejected(.staleContext(current: current.context, received: context)))
            return nil
        }
        return current
    }

    func exactRecord(
        _ context: MacPrivateSessionControlWireContext
    ) -> MacPrivateReceiverServiceOwnerRecord? {
        guard let record = records[context.owner], record.context == context else { return nil }
        return record
    }

    func nextForegroundContext() -> MacPrivateSessionControlWireContext? {
        if let activeContext, exactRecord(activeContext) != nil { return activeContext }
        return ownerOrder.compactMap { records[$0]?.context }.first
    }

    func finishStop() {
        guard lifecycle != .stopped else {
            drainStopCompletions()
            return
        }
        _ = invalidateCredentialRecovery()
        lifecycle = .stopped
        emit(.lifecycleChanged(.stopped))
        publishPresentation(force: false)
        drainStopCompletions()
    }

    func drainStopCompletions() {
        let pending = stopCompletions
        stopCompletions.removeAll()
        pending.forEach { $0() }
    }

    func emit(_ event: MacPrivateReceiverServiceEvent) {
        callbacks.onEvent(event)
    }
}
