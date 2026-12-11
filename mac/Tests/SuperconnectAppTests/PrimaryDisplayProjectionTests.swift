import Combine
import Foundation
import SuperconnectBaselineEntitlement
import SuperconnectCore
import SuperconnectMacPlatform
import XCTest
@testable import superconnect_app_standard

private final class PrimaryDisplayRecordingEngine: ConnectionEngine {
    private let state = CurrentValueSubject<ConnectionState, Never>(.connecting)
    private let primaryDisplay = CurrentValueSubject<PrimaryDisplayActivationState, Never>(.inactive)
    private let projectionSessions = PassthroughSubject<ProjectionSessionCommit, Never>()
    private let graphMutations = PassthroughSubject<DisplayGraphMutationRequest, Never>()
    private(set) var requests: [Bool] = []
    private(set) var projectionIntents: [ProjectionIntent] = []
    private(set) var projectionRevisions: [UInt64] = []
    private var nextProjectionRevision: UInt64 = 0
    private var currentProjectionCommit: ProjectionSessionCommit?
    var pendingRestore = false
    var disconnectDelay: TimeInterval = 0
    var disconnectOutcomes: [ConnectionDisconnectOutcome] = []
    private(set) var disconnectAsyncCount = 0
    private var graph: DisplayGraphMutationCoordinator?
    private var graphParticipant: DisplayGraphMutationCoordinator.Participant?
    private var graphSubscription: AnyCancellable?
    private let resourceDrainBarrier = HostResourceDrainBarrier()

    var statePublisher: AnyPublisher<ConnectionState, Never> { state.eraseToAnyPublisher() }
    var telemetryPublisher: AnyPublisher<SessionTelemetry, Never>? { nil }
    var primaryDisplayPublisher: AnyPublisher<PrimaryDisplayActivationState, Never>? {
        primaryDisplay.eraseToAnyPublisher()
    }
    var projectionSessionPublisher: AnyPublisher<ProjectionSessionCommit, Never>? {
        projectionSessions.eraseToAnyPublisher()
    }
    var hasPendingPrimaryDisplayRestore: Bool { pendingRestore }
    var hasRetainedPrimaryTopology: Bool { pendingRestore }
    var displayGraphMutationPublisher: AnyPublisher<DisplayGraphMutationRequest, Never>? {
        graphMutations.eraseToAnyPublisher()
    }
    var hasPendingDisplayGraphMutation: Bool {
        graphParticipant?.hasPendingMutation == true
    }

    func start(over target: TunnelTarget) {}
    func startRecovering(with source: ConnectionRecoverySource) -> Bool { true }
    func disconnect() {
        if pendingRestore { primaryDisplay.send(.restorationFailed) }
    }
    func disconnectAsync(completion: @escaping (ConnectionDisconnectOutcome) -> Void) {
        disconnectAsyncCount += 1
        let outcome = disconnectOutcomes.isEmpty
            ? (pendingRestore ? ConnectionDisconnectOutcome.restorePending : .complete)
            : disconnectOutcomes.removeFirst()
        if outcome == .restorePending { primaryDisplay.send(.restorationFailed) }
        DispatchQueue.global().asyncAfter(deadline: .now() + disconnectDelay) {
            completion(outcome)
        }
    }
    func setPrimaryDisplay(_ on: Bool) {
        setPrimaryDisplay(on, requiring: nil)
    }
    func setPrimaryDisplay(_ on: Bool, requiring commit: ProjectionSessionCommit?) {
        if on, let commit,
           currentProjectionCommit != commit
            || (graph?.currentEpoch ?? commit.displayGraphEpoch) != commit.displayGraphEpoch {
            primaryDisplay.send(.waitingForDisplay)
            return
        }
        requests.append(on)
        if !on {
            if pendingRestore { pendingRestore = false }
            primaryDisplay.send(.inactive)
        }
    }
    func setProjectionIntent(_ intent: ProjectionIntent) {
        _ = requestProjectionIntent(intent)
    }
    @discardableResult
    func requestProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        nextProjectionRevision += 1
        projectionIntents.append(intent)
        projectionRevisions.append(nextProjectionRevision)
        return nextProjectionRevision
    }
    @discardableResult
    func refreshProjectionIntent(_ intent: ProjectionIntent) -> UInt64 {
        requestProjectionIntent(intent)
    }
    func validateProjectionCommit(
        _ commit: ProjectionSessionCommit,
        completion: @escaping (ProjectionCommitValidation) -> Void
    ) {
        completion(currentProjectionCommit == commit ? .current : .stale)
    }
    func attachDisplayGraph(_ graph: DisplayGraphMutationCoordinator) {
        self.graph = graph
        let participant = graph.makeParticipant { $0() }
        graphParticipant = participant
        graphSubscription = graph.publisher
            .filter { $0.participantID == participant.id }
            .sink { [weak self] in self?.graphMutations.send($0) }
    }
    func requestDisplayGraphMutation(
        _ kind: DisplayGraphMutationKind,
        trace: @escaping () -> Void
    ) {
        graphParticipant?.requestSync(kind, operation: trace)
    }
    func requestTwoPhaseDisplayGraphMutation(
        _ kind: DisplayGraphMutationKind,
        trace: @escaping () -> Void
    ) {
        graphParticipant?.request(kind) { [resourceDrainBarrier] graphDone in
            resourceDrainBarrier.enqueue(dispatch: { $0() }) { transactionDone in
                trace()
                graphDone()
                transactionDone()
            }
        }
    }
    func enqueueResourceDrain(_ trace: @escaping () -> Void) {
        resourceDrainBarrier.enqueue(dispatch: { $0() }) { done in trace(); done() }
    }
    func send(_ value: PrimaryDisplayActivationState) { primaryDisplay.send(value) }
    func sendConnection(_ value: ConnectionState) { state.send(value) }
    func invalidateProjectionSession() { currentProjectionCommit = nil }
    func commitLastProjection(generation: Int = 1) {
        guard let revision = projectionRevisions.last, let intent = projectionIntents.last else {
            XCTFail("projection request missing")
            return
        }
        let commit = ProjectionSessionCommit(
            requestRevision: revision, sessionGeneration: generation, intent: intent,
            displayGraphEpoch: graph?.currentEpoch ?? 0
        )
        currentProjectionCommit = commit
        projectionSessions.send(commit)
    }
    func sendProjectionCommit(
        revision: UInt64,
        generation: Int,
        intent: ProjectionIntent,
        displayGraphEpoch: UInt64? = nil,
        makeCurrent: Bool = true
    ) {
        let commit = ProjectionSessionCommit(
            requestRevision: revision, sessionGeneration: generation, intent: intent,
            displayGraphEpoch: displayGraphEpoch ?? graph?.currentEpoch ?? 0
        )
        if makeCurrent { currentProjectionCommit = commit }
        projectionSessions.send(commit)
    }
}

private final class PrimaryDisplayUnusedTunnel: TunnelService {
    func open(for endpoint: Endpoint) async throws -> TunnelTarget {
        XCTFail("recovery test engine owns its tunnel")
        throw AppError.tunnelFailed
    }
    func close() {}
}

private struct ImmediatePrimaryRetryClock: RetryClock {
    func sleep(for seconds: TimeInterval) async {}
}

private final class ProjectionIntentRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [ProjectionIntent] = []
    func append(_ value: ProjectionIntent) {
        lock.lock(); values.append(value); lock.unlock()
    }
    var snapshot: [ProjectionIntent] {
        lock.lock(); defer { lock.unlock() }; return values
    }
}

@MainActor
final class PrimaryDisplayProjectionTests: XCTestCase {
    func testPromotionTargetsOnlyPreferredConnectionAndCanMoveAfterRestore() async {
        let first = PrimaryDisplayRecordingEngine()
        let second = PrimaryDisplayRecordingEngine()
        var engines = [first, second]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        let firstDevice = makeDevice(id: "pad-first")
        let secondDevice = makeDevice(id: "pad-second")
        coordinator.connect(firstDevice, as: .receiver)
        coordinator.connect(secondDevice, as: .receiver)

        let primaryIntent = ProjectionIntent(mode: .primary)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: secondDevice.id, primaryIntent: primaryIntent
        )
        XCTAssertTrue(first.requests.isEmpty)
        XCTAssertNotEqual(second.requests.last, true)
        second.commitLastProjection()
        await eventually { second.requests.last == true }
        XCTAssertEqual(second.requests, [true])
        XCTAssertEqual(second.projectionIntents.last?.mode, .primary)

        second.send(.active)
        await eventually { coordinator.primaryDisplayStates[secondDevice.id] == .active }
        coordinator.applyPrimaryDisplay(false)
        await eventually { second.projectionIntents.last?.mode == .extend }
        second.sendConnection(.connected)
        XCTAssertEqual(coordinator.primaryDisplayStates[secondDevice.id], .active)
        second.commitLastProjection(generation: 2)
        await eventually { coordinator.primaryDisplayStates[secondDevice.id] == .inactive }

        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: firstDevice.id, primaryIntent: primaryIntent
        )
        await eventually { first.projectionIntents.last?.mode == .primary }
        first.commitLastProjection()
        await eventually { first.requests.last == true }
        XCTAssertEqual(second.requests.last, false)
        XCTAssertEqual(second.projectionIntents.last?.mode, .extend)
        XCTAssertEqual(first.projectionIntents.last?.mode, .primary)
    }

    func testExplicitOfflineTargetNeverFallsBackToAnotherLiveConnection() async {
        let live = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: live)
        coordinator.connect(makeDevice(id: "pad-live"), as: .receiver)

        coordinator.applyPrimaryDisplay(
            true,
            preferredDeviceID: "pad-offline",
            primaryIntent: ProjectionIntent(mode: .primary)
        )

        XCTAssertTrue(live.requests.isEmpty)
        XCTAssertNotEqual(live.projectionIntents.last?.mode, .primary)
    }

    func testOfflinePersistedTargetCanTurnOffWithoutTouchingLivePeer() async {
        let suiteName = "sc.primary-display-offline-off.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let entitlements = StandardEntitlementProvider(.supporter)
        let live = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: live)
        coordinator.connect(makeDevice(id: "pad-live"), as: .receiver)
        let viewModel = AppViewModel(
            store: DeviceStore(sources: []), coordinator: coordinator,
            manual: ManualDiscovery(), entitlements: entitlements,
            preferenceStore: defaults
        )

        viewModel.setPrimaryDisplayEnabled(true, for: "pad-offline")
        XCTAssertTrue(viewModel.isPrimaryDisplayEnabled(for: "pad-offline"))
        XCTAssertTrue(live.requests.isEmpty)

        viewModel.setPrimaryDisplayEnabled(false, for: "pad-offline")
        await eventually {
            !viewModel.isPrimaryDisplayEnabled(for: "pad-offline")
                && defaults.string(forKey: AppViewModel.primaryDisplayTargetKey) == nil
        }
        XCTAssertTrue(live.requests.isEmpty)
    }

    func testConnectBindsPrimaryIntentOnlyToRegisteredTargetIdentity() {
        let unrelated = PrimaryDisplayRecordingEngine()
        let target = PrimaryDisplayRecordingEngine()
        var engines = [unrelated, target]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        let primary = ProjectionIntent(mode: .primary)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-target", primaryIntent: primary
        )

        coordinator.connect(makeDevice(id: "pad-unrelated"), as: .receiver, intent: primary)
        coordinator.connect(makeDevice(id: "pad-target"), as: .receiver, intent: primary)

        XCTAssertEqual(unrelated.projectionIntents.first?.mode, .extend)
        XCTAssertEqual(target.projectionIntents.first?.mode, .primary)
    }

    func testHandoffWaitsForOldRestoreAndExtendRenegotiationBeforeNewPromotion() async {
        let old = PrimaryDisplayRecordingEngine()
        let next = PrimaryDisplayRecordingEngine()
        var engines = [old, next]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "pad-old"), as: .receiver)
        coordinator.connect(makeDevice(id: "pad-next"), as: .receiver)
        old.sendConnection(.connected)
        next.sendConnection(.connected)
        let primary = ProjectionIntent(mode: .primary)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-old", primaryIntent: primary
        )
        old.commitLastProjection()
        await eventually { old.requests.last == true }
        old.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-old"] == .active }

        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-next", primaryIntent: primary
        )
        await eventually { old.projectionIntents.last?.mode == .extend }
        let staleRevision = old.projectionRevisions.dropLast().last!
        old.sendProjectionCommit(
            revision: staleRevision, generation: 1, intent: primary
        )
        old.sendConnection(.connected)
        XCTAssertNotEqual(next.requests.last, true, "new target must wait for old renegotiation")

        old.commitLastProjection(generation: 2)
        await eventually { next.projectionIntents.last?.mode == .primary }
        XCTAssertNotEqual(next.requests.last, true)
        next.commitLastProjection(generation: 2)
        await eventually { next.requests.last == true }
        XCTAssertEqual(next.projectionIntents.last?.mode, .primary)
    }

    func testHandoffAlsoWaitsWhenOldPrimarySessionIsStillRecovering() async {
        let old = PrimaryDisplayRecordingEngine()
        let next = PrimaryDisplayRecordingEngine()
        var engines = [old, next]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "pad-old"), as: .receiver)
        coordinator.connect(makeDevice(id: "pad-next"), as: .receiver)
        next.sendConnection(.connected)
        let primary = ProjectionIntent(mode: .primary)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-old", primaryIntent: primary
        )
        old.commitLastProjection()
        await eventually { old.requests.last == true }
        old.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-old"] == .active }
        old.sendConnection(.connecting)

        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-next", primaryIntent: primary
        )
        await eventually { old.projectionIntents.last?.mode == .extend }
        XCTAssertNotEqual(next.requests.last, true)

        old.sendConnection(.connected)
        XCTAssertNotEqual(next.requests.last, true)
        old.commitLastProjection(generation: 2)
        await eventually { next.projectionIntents.last?.mode == .primary }
        next.commitLastProjection(generation: 2)
        await eventually { next.requests.last == true }
    }

    func testOffIsNotPublishedUntilExtendRenegotiationReconnects() async {
        let engine = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        engine.sendConnection(.connected)
        coordinator.applyPrimaryDisplay(
            true,
            preferredDeviceID: "pad-primary",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        engine.commitLastProjection()
        await eventually { engine.requests.last == true }
        engine.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .active }

        coordinator.applyPrimaryDisplay(false, preferredDeviceID: "pad-primary")
        await eventually { engine.projectionIntents.last?.mode == .extend }
        engine.sendConnection(.connecting)
        XCTAssertEqual(coordinator.primaryDisplayStates["pad-primary"], .active)

        engine.sendConnection(.connected)
        XCTAssertEqual(coordinator.primaryDisplayStates["pad-primary"], .active)
        engine.commitLastProjection(generation: 2)
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .inactive }
    }

    func testDisconnectingOldSessionAfterRestoreCompletesPendingHandoff() async {
        let old = PrimaryDisplayRecordingEngine()
        let next = PrimaryDisplayRecordingEngine()
        var engines = [old, next]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "pad-old"), as: .receiver)
        coordinator.connect(makeDevice(id: "pad-next"), as: .receiver)
        old.sendConnection(.connected)
        next.sendConnection(.connected)
        let primary = ProjectionIntent(mode: .primary)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-old", primaryIntent: primary
        )
        old.commitLastProjection()
        await eventually { old.requests.last == true }
        old.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-old"] == .active }
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-next", primaryIntent: primary
        )
        await eventually { old.projectionIntents.last?.mode == .extend }

        coordinator.disconnect(deviceID: "pad-old")

        await eventually { next.projectionIntents.last?.mode == .primary }
        next.commitLastProjection(generation: 2)
        await eventually { next.requests.last == true }
        XCTAssertEqual(next.projectionIntents.last?.mode, .primary)
    }

    func testHostPipelinePublishesWaitingAndInactiveBeforeDisplayExists() async {
        let host = HostConnection(
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try! PortableSessionIdentity("primary-display-host-test"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            )
        )
        var observed: [PrimaryDisplayActivationState] = []
        let subscription = host.primaryDisplayPublisher?
            .receive(on: RunLoop.main)
            .sink { observed.append($0) }

        host.setPrimaryDisplay(true)
        await eventually { observed.last == .waitingForDisplay }
        host.setPrimaryDisplay(false)
        await eventually { observed.last == .inactive }

        host.disconnect()
        subscription?.cancel()
    }

    func testLiveOffOverridesPrimaryConnectIntentBeforePipelineBuild() async {
        let host = HostConnection(
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try! PortableSessionIdentity("primary-display-stale-intent-test"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            )
        )
        var observed: [PrimaryDisplayActivationState] = []
        let subscription = host.primaryDisplayPublisher?
            .receive(on: RunLoop.main)
            .sink { observed.append($0) }

        host.setProjectionIntent(ProjectionIntent(mode: .primary))
        host.setPrimaryDisplay(false)
        await eventually { observed.last == .inactive }
        XCTAssertNotEqual(observed.last, .waitingForDisplay)

        host.disconnect()
        subscription?.cancel()
    }

    func testHostConnectionRenegotiatesPrimaryModeBeforeNextSessionOpen() async {
        let intents = ProjectionIntentRecorder()
        let host = HostConnection(
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try! PortableSessionIdentity("primary-display-intent-reconfigure"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            ),
            retryClock: ImmediatePrimaryRetryClock(),
            sessionOpenProbe: { _, _, intent in intents.append(intent) }
        )
        host.setProjectionIntent(ProjectionIntent(mode: .primary))
        host.start(over: .dial(host: "127.0.0.1", port: 8_888))
        await eventually { intents.snapshot.last?.mode == .primary }

        host.setProjectionIntent(ProjectionIntent(mode: .extend))
        await eventually {
            intents.snapshot.count >= 2 && intents.snapshot.last?.mode == .extend
        }
        host.disconnect()
    }

    func testCoordinatorKeepsEngineOutcomeBoundToDeviceAndClearsItOnDetach() async {
        let engine = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: engine)
        let device = makeDevice()

        coordinator.connect(device, as: .receiver)
        await eventually { coordinator.primaryDisplayStates[device.id] == .inactive }

        engine.send(.promotionFailed)
        await eventually { coordinator.primaryDisplayStates[device.id] == .promotionFailed }

        coordinator.disconnect(deviceID: device.id)
        await eventually { coordinator.primaryDisplayStates[device.id] == nil }
    }

    func testDisconnectFailureRetainsEngineUntilOffRetriesRestore() async {
        let engine = PrimaryDisplayRecordingEngine()
        engine.pendingRestore = true
        let coordinator = makeCoordinator(engine: engine)
        let device = makeDevice()
        coordinator.connect(device, as: .receiver)

        coordinator.disconnect(deviceID: device.id)
        XCTAssertTrue(coordinator.connectedDeviceIDs.isEmpty)
        await eventually {
            coordinator.primaryDisplayStates[device.id] == .restorationFailed
        }

        coordinator.connect(device, as: .receiver)
        XCTAssertTrue(
            coordinator.connectedDeviceIDs.isEmpty,
            "reconnect must wait until old restore authority is resolved"
        )

        coordinator.applyPrimaryDisplay(false)
        await eventually { coordinator.primaryDisplayStates[device.id] == nil }
        XCTAssertEqual(engine.requests.last, false)
    }

    func testRequestedTargetResumesAfterFinalPendingRestoreCompletes() async {
        let pending = PrimaryDisplayRecordingEngine()
        pending.pendingRestore = true
        let target = PrimaryDisplayRecordingEngine()
        var engines = [pending, target]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "pad-pending"), as: .receiver)
        coordinator.disconnect(deviceID: "pad-pending")
        await eventually {
            coordinator.primaryDisplayStates["pad-pending"] == .restorationFailed
        }
        coordinator.connect(makeDevice(id: "pad-target"), as: .receiver)

        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-target",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        await eventually { target.projectionIntents.last?.mode == .primary }
        XCTAssertNotEqual(target.requests.last, true)
        target.commitLastProjection(generation: 2)
        await eventually { target.requests.last == true }
        XCTAssertNil(coordinator.primaryDisplayStates["pad-pending"])
    }

    func testViewModelRollsBackPromotionAndKeepsFailedRestoreRetryable() async {
        let suiteName = "sc.primary-display-projection.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let entitlements = StandardEntitlementProvider(.supporter)
        let engine = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        let viewModel = AppViewModel(
            store: DeviceStore(sources: []),
            coordinator: coordinator,
            manual: ManualDiscovery(),
            entitlements: entitlements,
            preferenceStore: defaults
        )

        let deviceID = "pad-primary"
        viewModel.setPrimaryDisplayEnabled(true, for: deviceID)
        XCTAssertTrue(viewModel.isPrimaryDisplayEnabled(for: deviceID))
        engine.commitLastProjection()
        await eventually { engine.requests.last == true }
        XCTAssertEqual(engine.requests.last, true)

        engine.send(.promotionFailed)
        await eventually {
            !viewModel.isPrimaryDisplayEnabled(for: deviceID)
                && viewModel.primaryDisplayNotice(for: deviceID) == .promotionFailed
                && engine.requests.last == false
        }
        XCTAssertNil(defaults.string(forKey: "sc.primaryDisplay.target"))

        engine.send(.inactive)
        await eventually { engine.projectionIntents.last?.mode == .extend }
        engine.commitLastProjection(generation: 2)
        await eventually {
            viewModel.primaryDisplayNotice(for: deviceID) == .promotionFailed
        }
        viewModel.setPrimaryDisplayEnabled(true, for: deviceID)
        XCTAssertNil(viewModel.primaryDisplayNotice(for: deviceID))
        await eventually { engine.projectionIntents.last?.mode == .primary }
        engine.commitLastProjection(generation: 3)
        await eventually { engine.requests.last == true }
        engine.send(.active)
        await eventually { viewModel.primaryDisplayState(for: deviceID) == .active }

        viewModel.setPrimaryDisplayEnabled(false, for: deviceID)
        let requestCountBeforeFailure = engine.requests.count
        engine.send(.restorationFailed)
        await eventually {
            viewModel.isPrimaryDisplayEnabled(for: deviceID)
                && viewModel.primaryDisplayNotice(for: deviceID) == .restorationFailed
        }
        XCTAssertEqual(
            engine.requests.count,
            requestCountBeforeFailure,
            "projecting a failed restore must not issue a fresh promotion"
        )
        XCTAssertEqual(defaults.string(forKey: "sc.primaryDisplay.target"), deviceID)

        viewModel.setPrimaryDisplayEnabled(false, for: deviceID)
        XCTAssertEqual(engine.requests.last, false, "explicit OFF retries the retained token")
        engine.send(.inactive)
        await eventually { engine.projectionIntents.last?.mode == .extend }
        engine.commitLastProjection(generation: 4)
        await eventually {
            !viewModel.isPrimaryDisplayEnabled(for: deviceID)
                && viewModel.primaryDisplayNotice(for: deviceID) == nil
        }
    }

    func testViewModelBindsTargetAndFailureNoticeToOnlyOneDevice() async {
        let suiteName = "sc.primary-display-per-device.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let entitlements = StandardEntitlementProvider(.supporter)
        let first = PrimaryDisplayRecordingEngine()
        let second = PrimaryDisplayRecordingEngine()
        var engines = [first, second]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        let firstDevice = makeDevice(id: "pad-a")
        let secondDevice = makeDevice(id: "pad-b")
        coordinator.connect(firstDevice, as: .receiver)
        coordinator.connect(secondDevice, as: .receiver)
        let viewModel = AppViewModel(
            store: DeviceStore(sources: []), coordinator: coordinator,
            manual: ManualDiscovery(), entitlements: entitlements,
            preferenceStore: defaults
        )

        viewModel.setPrimaryDisplayEnabled(true, for: firstDevice.id)
        XCTAssertTrue(viewModel.isPrimaryDisplayEnabled(for: firstDevice.id))
        XCTAssertFalse(viewModel.isPrimaryDisplayEnabled(for: secondDevice.id))
        first.commitLastProjection()
        await eventually { first.requests.last == true }
        first.send(.promotionFailed)
        await eventually {
            viewModel.primaryDisplayNotice(for: firstDevice.id) == .promotionFailed
        }
        XCTAssertNil(viewModel.primaryDisplayNotice(for: secondDevice.id))
    }

    func testBusyNonTargetDoesNotTurnOffValidActiveHolder() async {
        let suiteName = "sc.primary-display-busy-holder.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let entitlements = StandardEntitlementProvider(.supporter)
        let holder = PrimaryDisplayRecordingEngine()
        let contender = PrimaryDisplayRecordingEngine()
        var engines = [holder, contender]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "pad-holder"), as: .receiver)
        coordinator.connect(makeDevice(id: "pad-contender"), as: .receiver)
        let viewModel = AppViewModel(
            store: DeviceStore(sources: []), coordinator: coordinator,
            manual: ManualDiscovery(), entitlements: entitlements,
            preferenceStore: defaults
        )
        viewModel.setPrimaryDisplayEnabled(true, for: "pad-holder")
        holder.commitLastProjection()
        await eventually { holder.requests.last == true }
        holder.send(.active)
        contender.send(.busy)
        await eventually {
            viewModel.primaryDisplayState(for: "pad-holder") == .active
                && viewModel.primaryDisplayState(for: "pad-contender") == .inactive
                && viewModel.primaryDisplayNotice(for: "pad-contender") == .promotionFailed
        }

        XCTAssertTrue(viewModel.isPrimaryDisplayEnabled(for: "pad-holder"))
        XCTAssertEqual(holder.requests.last, true)
        XCTAssertFalse(holder.requests.contains(false))
        XCTAssertNil(viewModel.primaryDisplayNotice(for: "pad-holder"))
        XCTAssertEqual(contender.requests.last, false)
        XCTAssertEqual(
            viewModel.primaryDisplayNotice(for: "pad-contender"), .promotionFailed
        )
    }

    func testGraphMutationRestoresAndCommitsExtendBeforeGrantThenFreshPrimary() async {
        let graph = DisplayGraphMutationCoordinator()
        let holder = PrimaryDisplayRecordingEngine()
        let requester = PrimaryDisplayRecordingEngine()
        holder.attachDisplayGraph(graph)
        requester.attachDisplayGraph(graph)
        var engines = [holder, requester]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "holder"), as: .receiver)
        coordinator.connect(makeDevice(id: "requester"), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "holder", primaryIntent: ProjectionIntent(mode: .primary)
        )
        holder.commitLastProjection()
        await eventually { holder.requests.last == true }
        holder.send(.active)
        var mutationCount = 0

        requester.requestDisplayGraphMutation(.reconfigure) { mutationCount += 1 }
        await eventually { holder.requests.last == false }
        XCTAssertEqual(mutationCount, 0)
        await eventually { holder.projectionIntents.last?.mode == .extend }
        holder.commitLastProjection(generation: 2)
        await eventually { mutationCount == 1 }
        await eventually {
            holder.projectionIntents.last?.mode == .primary
                && holder.projectionRevisions.count >= 3
        }
        XCTAssertNotEqual(holder.requests.last, true, "old commit cannot repromote new graph")
        holder.commitLastProjection(generation: 3)
        await eventually { holder.requests.last == true }
    }

    func testSameEnginePrimaryReconfigureUsesTwoPhaseGraphThenDrainWithoutCycle() async {
        let graph = DisplayGraphMutationCoordinator()
        let engine = PrimaryDisplayRecordingEngine()
        engine.attachDisplayGraph(graph)
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-primary",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        engine.commitLastProjection(generation: 1)
        await eventually { engine.requests.last == true }
        engine.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .active }

        var mutationModes: [ProjectionMode] = []
        var sessionDrainRan = false
        engine.requestTwoPhaseDisplayGraphMutation(.reconfigure) {
            mutationModes.append(engine.projectionIntents.last!.mode)
        }
        engine.requestTwoPhaseDisplayGraphMutation(.reconfigure) {
            mutationModes.append(engine.projectionIntents.last!.mode)
        }
        await eventually { engine.projectionIntents.last?.mode == .extend }
        engine.enqueueResourceDrain { sessionDrainRan = true }
        await eventually { sessionDrainRan }
        XCTAssertTrue(mutationModes.isEmpty, "graph mutation must still await exact EXTEND proof")

        engine.commitLastProjection(generation: 2)
        await eventually { mutationModes.count == 2 }
        XCTAssertEqual(mutationModes, [.extend, .extend])
        await eventually { engine.projectionIntents.last?.mode == .primary }
        engine.commitLastProjection(generation: 3)
        await eventually { engine.requests.last == true }
    }

    func testRestoreFailureKeepsGraphRequestUntilRetryExtendAndOneMutation() async {
        let graph = DisplayGraphMutationCoordinator()
        let holder = PrimaryDisplayRecordingEngine()
        let requester = PrimaryDisplayRecordingEngine()
        holder.attachDisplayGraph(graph)
        requester.attachDisplayGraph(graph)
        var engines = [holder, requester]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "holder"), as: .receiver)
        coordinator.connect(makeDevice(id: "requester"), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "holder", primaryIntent: ProjectionIntent(mode: .primary)
        )
        holder.commitLastProjection()
        await eventually { holder.requests.last == true }
        holder.send(.active)
        holder.pendingRestore = true
        var mutationCount = 0
        requester.requestDisplayGraphMutation(.destroy) { mutationCount += 1 }
        await eventually { holder.requests.last == false }
        holder.send(.restorationFailed)
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(mutationCount, 0)

        holder.pendingRestore = false
        coordinator.applyPrimaryDisplay(false, preferredDeviceID: "holder")
        await eventually { holder.projectionIntents.last?.mode == .extend }
        holder.commitLastProjection(generation: 2)
        await eventually { mutationCount == 1 }
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(mutationCount, 1)
    }

    func testRetainedTopologyWhileWaitingStillRestoresBeforeGraphMutation() async {
        let graph = DisplayGraphMutationCoordinator()
        let holder = PrimaryDisplayRecordingEngine()
        let requester = PrimaryDisplayRecordingEngine()
        holder.attachDisplayGraph(graph)
        requester.attachDisplayGraph(graph)
        var engines = [holder, requester]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "holder"), as: .receiver)
        coordinator.connect(makeDevice(id: "requester"), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "holder", primaryIntent: ProjectionIntent(mode: .primary)
        )
        holder.commitLastProjection()
        await eventually { holder.requests.last == true }
        holder.pendingRestore = true
        holder.send(.waitingForDisplay)
        var mutationCount = 0

        requester.requestDisplayGraphMutation(.destroy) { mutationCount += 1 }
        await eventually { holder.requests.last == false }
        XCTAssertEqual(mutationCount, 0)
        holder.pendingRestore = false
        holder.send(.inactive)
        await eventually { holder.projectionIntents.last?.mode == .extend }
        holder.commitLastProjection(generation: 2)
        await eventually { mutationCount == 1 }
    }

    func testGraphBuildCannotPromoteFromCapturedPrimaryContext() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let source = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/superconnect-app/Services/Connection/Role/HostSourcePipeline.swift"
            )
        let text = try String(contentsOf: source)
        XCTAssertFalse(text.contains("primaryDisplayEnabled = context.primaryDisplayEnabled"))
        XCTAssertEqual(text.components(separatedBy: "primaryDisplayDriver.promote(").count - 1, 1)
    }

    func testSameDisplayRecoveryPreservesProvenActiveLeaseAndOnlyBlocksFailedRepair() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let source = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(
                "Sources/superconnect-app/Services/Connection/Role/HostSourcePipeline.swift"
            )
        let text = try String(contentsOf: source)
        let buildAuthorized = text.components(
            separatedBy: "private func buildAuthorized"
        )[1].components(separatedBy: "private func displayConfiguration")[0]
        XCTAssertTrue(buildAuthorized.contains("primaryDisplayDriver.requiresRestorationRepair"))
        XCTAssertFalse(buildAuthorized.contains("primaryDisplayDriver.hasPendingRestore"))
        XCTAssertFalse(
            buildAuthorized.contains("primaryDisplayDriver.restore()"),
            "session rebuild must not restore a valid active topology token"
        )
    }

    func testRecoveryDrainAndEveryPipelineGraphMutationShareOneEngineBarrier() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        let roleDirectory = testFile
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/superconnect-app/Services/Connection/Role")
        let host = try String(
            contentsOf: roleDirectory.appendingPathComponent("HostConnection.swift")
        )
        let drain = try String(
            contentsOf: roleDirectory.appendingPathComponent("HostConnection+DisplayGraph.swift")
        )
        let pipeline = try String(
            contentsOf: roleDirectory.appendingPathComponent("HostSourcePipeline.swift")
        )

        XCTAssertEqual(
            host.components(separatedBy: "let resourceDrainBarrier = HostResourceDrainBarrier()").count - 1,
            1
        )
        XCTAssertTrue(host.contains("resourceDrainBarrier: resourceDrainBarrier"))
        XCTAssertTrue(drain.contains("resourceDrainBarrier.enqueue"))
        XCTAssertTrue(pipeline.contains("private func runUnderResourceBarrier"))
        XCTAssertGreaterThanOrEqual(
            pipeline.components(separatedBy: "runUnderResourceBarrier").count - 1,
            4,
            "build, reconfigure and terminal destroy must share the recovery drain barrier"
        )
        XCTAssertTrue(
            pipeline.contains("displayGraphParticipant.whenDrained")
                && pipeline.contains("resourceDrainBarrier.whenDrained")
        )
    }

    func testSameRevisionOldGenerationDoesNotConsumeFreshTargetCommit() async {
        let engine = PrimaryDisplayRecordingEngine()
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-primary",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        let revision = engine.projectionRevisions.last!
        let intent = engine.projectionIntents.last!
        engine.sendProjectionCommit(
            revision: revision, generation: 1, intent: intent, makeCurrent: false
        )
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .waitingForDisplay }
        XCTAssertFalse(engine.requests.contains(true))
        engine.sendProjectionCommit(revision: revision, generation: 2, intent: intent)
        await eventually { engine.requests.filter { $0 }.count == 1 }
        engine.send(.active)
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .active }
    }

    func testStaleGraphEpochDoesNotConsumeFreshTargetCommit() async {
        let graph = DisplayGraphMutationCoordinator()
        let engine = PrimaryDisplayRecordingEngine()
        engine.attachDisplayGraph(graph)
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "pad-primary",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        let revision = engine.projectionRevisions.last!
        let intent = engine.projectionIntents.last!
        let staleEpoch = graph.currentEpoch
        let unrelated = graph.makeParticipant { $0() }
        var request: DisplayGraphMutationRequest?
        let subscription = graph.publisher
            .filter { $0.participantID == unrelated.id }
            .sink { request = $0 }
        unrelated.requestSync(.create) {}
        await eventually { request != nil }
        XCTAssertEqual(request!.grant { _ in }, .granted)
        await eventually { !unrelated.hasPendingMutation }

        engine.sendProjectionCommit(
            revision: revision, generation: 1, intent: intent,
            displayGraphEpoch: staleEpoch
        )
        await eventually { coordinator.primaryDisplayStates["pad-primary"] == .waitingForDisplay }
        XCTAssertFalse(engine.requests.contains(true))
        engine.sendProjectionCommit(revision: revision, generation: 1, intent: intent)
        await eventually { engine.requests.last == true }
        subscription.cancel()
    }

    func testStaleGenerationExtendCommitCannotGrantGraphMutation() async {
        let graph = DisplayGraphMutationCoordinator()
        let holder = PrimaryDisplayRecordingEngine()
        let requester = PrimaryDisplayRecordingEngine()
        holder.attachDisplayGraph(graph)
        requester.attachDisplayGraph(graph)
        var engines = [holder, requester]
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engines.removeFirst() },
            policy: DefaultConnectionPolicy()
        )
        coordinator.connect(makeDevice(id: "holder"), as: .receiver)
        coordinator.connect(makeDevice(id: "requester"), as: .receiver)
        coordinator.applyPrimaryDisplay(
            true, preferredDeviceID: "holder",
            primaryIntent: ProjectionIntent(mode: .primary)
        )
        holder.commitLastProjection(generation: 1)
        await eventually { holder.requests.last == true }
        holder.send(.active)

        var mutationCount = 0
        requester.requestDisplayGraphMutation(.destroy) { mutationCount += 1 }
        await eventually { holder.projectionIntents.last?.mode == .extend }
        let revision = holder.projectionRevisions.last!
        let extend = holder.projectionIntents.last!
        holder.sendProjectionCommit(
            revision: revision, generation: 1, intent: extend, makeCurrent: false
        )
        try? await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(mutationCount, 0)

        holder.sendProjectionCommit(revision: revision, generation: 2, intent: extend)
        await eventually { mutationCount == 1 }
    }

    func testNormalDisconnectReturnsBeforeAsyncEngineCleanup() async {
        let engine = PrimaryDisplayRecordingEngine()
        engine.disconnectDelay = 0.2
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        let started = ProcessInfo.processInfo.systemUptime
        coordinator.disconnect(deviceID: "pad-primary")
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - started, 0.1)
        XCTAssertFalse(coordinator.connectedDeviceIDs.contains("pad-primary"))
    }

    func testShutdownRetriesAlreadyDisconnectingRestoreInsteadOfStrandingWaiter() async {
        let engine = PrimaryDisplayRecordingEngine()
        engine.disconnectDelay = 0.01
        engine.disconnectOutcomes = [.restorePending, .complete]
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        coordinator.disconnect(deviceID: "pad-primary")
        let work = coordinator.takeShutdownWork()
        XCTAssertEqual(work.count, 1)
        let completed = expectation(description: "disconnecting shutdown work completed")
        DispatchQueue.global().async {
            work[0].perform()
            completed.fulfill()
        }

        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(engine.disconnectAsyncCount, 2)
        XCTAssertNil(coordinator.primaryDisplayStates["pad-primary"])
        XCTAssertTrue(coordinator.pendingPrimaryRestores.isEmpty)
    }

    func testShutdownRetriesTransientRestoreForLiveConnection() async {
        let engine = PrimaryDisplayRecordingEngine()
        engine.disconnectOutcomes = [.restorePending, .complete]
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)

        let work = coordinator.takeShutdownWork()
        let completed = expectation(description: "live shutdown restore retried")
        DispatchQueue.global().async { work[0].perform(); completed.fulfill() }

        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(engine.disconnectAsyncCount, 2)
    }

    func testShutdownRetriesTransientRestoreForPendingConnection() async {
        let engine = PrimaryDisplayRecordingEngine()
        engine.disconnectOutcomes = [.restorePending, .restorePending, .complete]
        let coordinator = makeCoordinator(engine: engine)
        coordinator.connect(makeDevice(), as: .receiver)
        coordinator.disconnect(deviceID: "pad-primary")
        await eventually { coordinator.pendingPrimaryRestores["pad-primary"] != nil }

        let work = coordinator.takeShutdownWork()
        let completed = expectation(description: "pending shutdown restore retried")
        DispatchQueue.global().async { work[0].perform(); completed.fulfill() }

        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(engine.disconnectAsyncCount, 3)
    }

    private func makeCoordinator(
        engine: PrimaryDisplayRecordingEngine
    ) -> ConnectionCoordinator {
        ConnectionCoordinator(
            tunnelFor: { _ in PrimaryDisplayUnusedTunnel() },
            engineFor: { _ in engine },
            policy: DefaultConnectionPolicy()
        )
    }

    private func makeDevice(id: String = "pad-primary") -> Device {
        Device(
            id: id,
            name: "MatePad",
            transport: .wired,
            capabilities: .canReceive,
            endpoint: .wiredHdc(serial: id, port: 8_888)
        )
    }

    private func eventually(
        timeout: TimeInterval = 1,
        _ predicate: @escaping @MainActor () -> Bool
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(predicate())
    }
}
