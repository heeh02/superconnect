import Combine
import XCTest
import SuperconnectCore
import SuperconnectMacPlatform
@testable import superconnect_app_standard

private actor ManualRetryClock: RetryClock {
    private var permits = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func sleep(for seconds: TimeInterval) async {
        if permits > 0 {
            permits -= 1
            return
        }
        await withCheckedContinuation { waiters.append($0) }
    }

    func advance() {
        guard !waiters.isEmpty else {
            permits += 1
            return
        }
        waiters.removeFirst().resume()
    }
}

private final class RetryTunnel: TunnelService {
    private let lock = NSLock()
    private var attempts = 0
    private var closeCount = 0

    var attemptCount: Int { locked { attempts } }

    func open(for endpoint: Endpoint) async throws -> TunnelTarget {
        let attempt = locked {
            attempts += 1
            return attempts
        }
        if attempt == 1 { throw AppError.tunnelFailed }
        return .dial(host: "127.0.0.1", port: 50_001)
    }

    func close() {
        locked { closeCount += 1 }
    }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class TerminalTunnel: TunnelService {
    private(set) var attempts = 0

    func open(for endpoint: Endpoint) async throws -> TunnelTarget {
        attempts += 1
        throw AppError.hdcNotFound
    }

    func close() {}
}

private final class RecordingEngine: ConnectionEngine {
    private let state = CurrentValueSubject<ConnectionState, Never>(.connecting)
    private(set) var startedTargets: [TunnelTarget] = []
    private(set) var projectionIntents: [ProjectionIntent] = []
    private(set) var reopenHook: (() async -> TunnelReopenResult)?

    var statePublisher: AnyPublisher<ConnectionState, Never> { state.eraseToAnyPublisher() }
    var telemetryPublisher: AnyPublisher<SessionTelemetry, Never>? { nil }

    func start(over target: TunnelTarget) {
        startedTargets.append(target)
    }

    func disconnect() {}

    func setProjectionIntent(_ intent: ProjectionIntent) {
        projectionIntents.append(intent)
    }

    func setTunnelReopen(_ reopen: (() async -> TunnelReopenResult)?) {
        reopenHook = reopen
    }

    func send(_ connectionState: ConnectionState) {
        state.send(connectionState)
    }
}

/// Tunnel that just records the endpoints it was asked to open (for endpoint-refresh assertions).
private final class EndpointRecordingTunnel: TunnelService {
    private(set) var opened: [Endpoint] = []
    private(set) var closeCount = 0

    func open(for endpoint: Endpoint) async throws -> TunnelTarget {
        opened.append(endpoint)
        guard case let .tcp(host, port) = endpoint else { throw AppError.tunnelFailed }
        return .dial(host: host, port: port)
    }

    func close() { closeCount += 1 }
}

private actor ReopenScript {
    private var results: [TunnelReopenResult]
    private(set) var callCount = 0

    init(_ results: [TunnelReopenResult]) {
        self.results = results
    }

    func next() -> TunnelReopenResult {
        callCount += 1
        return results.removeFirst()
    }
}

private final class SessionOpenRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var targets: [(String, UInt16)] = []

    func record(host: String, port: UInt16) {
        lock.lock()
        targets.append((host, port))
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return targets.count
    }

    var last: (String, UInt16)? {
        lock.lock()
        defer { lock.unlock() }
        return targets.last
    }
}

private final class ConnectionStateRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var states: [ConnectionState] = []

    func record(_ state: ConnectionState) {
        lock.lock()
        states.append(state)
        lock.unlock()
    }

    var last: ConnectionState? {
        lock.lock()
        defer { lock.unlock() }
        return states.last
    }
}

private final class ShutdownRecordingEngine: ConnectionEngine, @unchecked Sendable {
    private let state = CurrentValueSubject<ConnectionState, Never>(.connecting)
    private let lock = NSLock()
    private var disconnects = 0

    var statePublisher: AnyPublisher<ConnectionState, Never> { state.eraseToAnyPublisher() }
    var telemetryPublisher: AnyPublisher<SessionTelemetry, Never>? { nil }
    var disconnectCount: Int { locked { disconnects } }

    func start(over target: TunnelTarget) {}
    func startRecovering(with source: ConnectionRecoverySource) -> Bool { true }
    func disconnect() { locked { disconnects += 1 } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

private final class ShutdownRecordingTunnel: TunnelService, @unchecked Sendable {
    private let lock = NSLock()
    private var closes = 0

    var closeCount: Int { locked { closes } }
    func open(for endpoint: Endpoint) async throws -> TunnelTarget {
        XCTFail("active recovery engine must own opening")
        throw AppError.tunnelFailed
    }
    func close() { locked { closes += 1 } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

@MainActor
final class ConnectionCoordinatorTests: XCTestCase {
    func testShutdownWorkDetachesRegistryAndStopsEachInternalResourceExactlyOnce() async {
        let tunnel = ShutdownRecordingTunnel()
        let engine = ShutdownRecordingEngine()
        var receivedContext: ConnectionEngineContext?
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in tunnel },
            engineFor: { context in
                receivedContext = context
                return engine
            },
            policy: DefaultConnectionPolicy()
        )
        let device = makeDevice()
        coordinator.connect(device, as: .receiver)

        XCTAssertEqual(receivedContext, .init(role: .receiver, endpoint: device.endpoint))

        let work = coordinator.takeShutdownWork()
        let reentrantWork = coordinator.takeShutdownWork()

        XCTAssertEqual(work.count, 1)
        XCTAssertTrue(reentrantWork.isEmpty)
        XCTAssertTrue(coordinator.connectedDeviceIDs.isEmpty)
        XCTAssertEqual(coordinator.state(for: device.id), .idle)
        let completed = expectation(description: "shutdown work completed")
        DispatchQueue.global().async {
            work.forEach { $0.perform() }
            completed.fulfill()
        }
        await fulfillment(of: [completed], timeout: 1)
        XCTAssertEqual(engine.disconnectCount, 1)
        XCTAssertEqual(tunnel.closeCount, 1)
    }

    func testAuthorizedProjectionIntentReachesEngineBeforeTunnelStart() async {
        let tunnel = RetryTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let coordinator = makeCoordinator(tunnel: tunnel, engine: engine, clock: clock)
        let intent = ProjectionIntent(
            localRole: .source,
            mode: .mirror,
            inputPolicy: .remoteControl,
            transportProfile: .udpV2
        )

        // Receiver role avoids invoking host-side macOS TCC preflight in this coordinator-only test.
        coordinator.connect(makeDevice(), as: .receiver, intent: intent)

        XCTAssertEqual(engine.projectionIntents, [intent])
        XCTAssertTrue(engine.startedTargets.isEmpty)
        coordinator.disconnect(deviceID: "pad-1")
        await clock.advance()
    }

    func testInitialTunnelFailureRetainsConnectionAndRetries() async {
        let tunnel = RetryTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in tunnel },
            engineFor: { _ in engine },
            policy: DefaultConnectionPolicy(),
            retryClock: clock
        )
        let device = Device(
            id: "pad-1",
            name: "MatePad",
            transport: .wired,
            capabilities: .canReceive,
            endpoint: .wiredHdc(serial: "pad-1", port: 8_888)
        )

        coordinator.connect(device, as: .receiver)

        await eventually { coordinator.state(for: device.id) == .waitingForDevice }
        XCTAssertEqual(coordinator.managedDeviceSnapshots.map(\.id), [device.id])
        XCTAssertEqual(engine.startedTargets.count, 0)

        await clock.advance()
        await eventually { engine.startedTargets.count == 1 }
        XCTAssertEqual(tunnel.attemptCount, 2)
        XCTAssertEqual(coordinator.state(for: device.id), .connecting)
    }

    func testDisconnectCancelsPendingInitialRetry() async {
        let tunnel = RetryTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let coordinator = makeCoordinator(tunnel: tunnel, engine: engine, clock: clock)
        let device = makeDevice()

        coordinator.connect(device, as: .receiver)
        await eventually { coordinator.state(for: device.id) == .waitingForDevice }

        coordinator.disconnect(deviceID: device.id)
        await clock.advance()
        try? await Task.sleep(nanoseconds: 10_000_000)

        XCTAssertEqual(tunnel.attemptCount, 1)
        XCTAssertTrue(coordinator.managedDeviceSnapshots.isEmpty)
        XCTAssertTrue(engine.startedTargets.isEmpty)
    }

    func testPermanentBridgeErrorFailsWithoutRetry() async {
        let tunnel = TerminalTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let coordinator = makeCoordinator(tunnel: tunnel, engine: engine, clock: clock)
        let device = makeDevice()

        coordinator.connect(device, as: .receiver)

        await eventually { coordinator.state(for: device.id) == .failed(.hdcNotFound) }
        await clock.advance()
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(tunnel.attempts, 1)
        XCTAssertTrue(coordinator.managedDeviceSnapshots.isEmpty)
    }

    /// A wireless device's IP can change under a live connection (DHCP / roam). The reconnect path
    /// must dial the endpoint the refresher reports NOW, not the connect-time snapshot.
    func testWirelessReconnectDialsRefreshedEndpoint() async {
        let tunnel = EndpointRecordingTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let stale = Endpoint.tcp(host: "192.168.1.23", port: 8_888)
        let fresh = Endpoint.tcp(host: "192.168.3.45", port: 8_889)
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in tunnel },
            engineFor: { _ in engine },
            policy: DefaultConnectionPolicy(),
            retryClock: clock,
            endpointRefresher: { _ in fresh }
        )
        let device = Device(
            id: "mdns:MatePad",
            name: "MatePad",
            transport: .wireless,
            capabilities: .canReceive,
            endpoint: stale,
            peerKey: "0123456789abcdef"
        )

        coordinator.connect(device, as: .receiver)
        await eventually { !engine.startedTargets.isEmpty }
        XCTAssertEqual(tunnel.opened, [fresh])   // first attempt also uses the fresh endpoint

        let result = await engine.reopenHook?()
        guard case .ready(.dial(let host, let port)) = result else {
            XCTFail("reopen should yield a dial target"); return
        }
        XCTAssertEqual(tunnel.opened, [fresh, fresh])   // re-opened against the refreshed endpoint
        XCTAssertEqual(host, "192.168.3.45")
        XCTAssertEqual(port, 8_889)
        XCTAssertEqual(tunnel.closeCount, 1)            // close-before-reopen ordering preserved
        coordinator.disconnect(deviceID: device.id)
    }

    /// A discovery gap is a wait condition. Neither initial open nor the engine's reopen hook may
    /// reinterpret it as permission to dial the connect-time wireless snapshot.
    func testWirelessDiscoveryGapNeverDialsSnapshot() async {
        let tunnel = EndpointRecordingTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let stale = Endpoint.tcp(host: "192.168.1.23", port: 8_888)
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in tunnel },
            engineFor: { _ in engine },
            policy: DefaultConnectionPolicy(),
            retryClock: clock,
            endpointRefresher: { _ in nil }
        )
        let device = Device(
            id: "mdns:MatePad",
            name: "MatePad",
            transport: .wireless,
            capabilities: .canReceive,
            endpoint: stale,
            peerKey: "0123456789abcdef"
        )

        coordinator.connect(device, as: .receiver)
        await eventually { coordinator.state(for: device.id) == .waitingForDevice }
        XCTAssertTrue(engine.startedTargets.isEmpty)
        XCTAssertTrue(tunnel.opened.isEmpty)

        let result = await engine.reopenHook?()
        guard case .unavailable(.tunnelFailed) = result else {
            XCTFail("reopen should wait without a current discovery endpoint"); return
        }
        XCTAssertTrue(tunnel.opened.isEmpty)
        coordinator.disconnect(deviceID: device.id)
        await clock.advance()
    }

    func testFreshlyObservedSameWirelessEndpointStillDials() async {
        let tunnel = EndpointRecordingTunnel()
        let engine = RecordingEngine()
        let endpoint = Endpoint.tcp(host: "192.168.1.23", port: 8_888)
        let coordinator = ConnectionCoordinator(
            tunnelFor: { _ in tunnel }, engineFor: { _ in engine },
            policy: DefaultConnectionPolicy(), retryClock: ManualRetryClock(),
            endpointRefresher: { _ in endpoint })
        let device = Device(
            id: "mdns:MatePad", name: "MatePad", transport: .wireless,
            capabilities: .canReceive, endpoint: endpoint, peerKey: "0123456789abcdef")

        coordinator.connect(device, as: .receiver)
        await eventually { engine.startedTargets.count == 1 }
        XCTAssertEqual(tunnel.opened, [endpoint])
        coordinator.disconnect(deviceID: device.id)
    }

    func testEngineStateCannotOverrideWaitingBeforeEngineStarts() async {
        let tunnel = RetryTunnel()
        let engine = RecordingEngine()
        let clock = ManualRetryClock()
        let coordinator = makeCoordinator(tunnel: tunnel, engine: engine, clock: clock)
        let device = makeDevice()

        coordinator.connect(device, as: .receiver)
        await eventually { coordinator.state(for: device.id) == .waitingForDevice }

        engine.send(.idle)
        try? await Task.sleep(nanoseconds: 10_000_000)

        XCTAssertEqual(coordinator.state(for: device.id), .waitingForDevice)
        coordinator.disconnect(deviceID: device.id)
        await clock.advance()
    }

    func testReconnectNeverDialsStaleTarget() async {
        let clock = ManualRetryClock()
        let opens = SessionOpenRecorder()
        let states = ConnectionStateRecorder()
        let script = ReopenScript([
            .unavailable(.tunnelFailed),
            .unavailable(.tunnelFailed),
            .ready(.dial(host: "127.0.0.1", port: 50_099)),
        ])
        let host = HostConnection(
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try! PortableSessionIdentity("mac-app-tests"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            ),
            retryClock: clock,
            sessionOpenProbe: { host, port, _ in opens.record(host: host, port: port) }
        )
        let stateSubscription = host.statePublisher.sink(receiveValue: states.record)
        host.setTunnelReopen { await script.next() }
        host.start(over: .dial(host: "127.0.0.1", port: 50_001))
        await eventually { opens.count == 1 }

        host.wakeReconnect()
        await clock.advance()
        await eventuallyAsync { await script.callCount == 1 }
        await eventually { states.last == .waitingForDevice }
        XCTAssertEqual(opens.count, 1)
        XCTAssertEqual(states.last, .waitingForDevice)

        await clock.advance()
        await eventuallyAsync { await script.callCount == 2 }
        XCTAssertEqual(opens.count, 1)

        await clock.advance()
        await eventually { opens.count == 2 }
        XCTAssertEqual(opens.last?.0, "127.0.0.1")
        XCTAssertEqual(opens.last?.1, 50_099)

        host.disconnect()
        stateSubscription.cancel()
    }

    private func makeCoordinator(
        tunnel: TunnelService,
        engine: RecordingEngine,
        clock: RetryClock
    ) -> ConnectionCoordinator {
        ConnectionCoordinator(
            tunnelFor: { _ in tunnel },
            engineFor: { _ in engine },
            policy: DefaultConnectionPolicy(),
            retryClock: clock
        )
    }

    private func makeDevice() -> Device {
        Device(
            id: "pad-1",
            name: "MatePad",
            transport: .wired,
            capabilities: .canReceive,
            endpoint: .wiredHdc(serial: "pad-1", port: 8_888)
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

    private func eventuallyAsync(
        timeout: TimeInterval = 1,
        _ predicate: @escaping () async -> Bool
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !(await predicate()), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        let satisfied = await predicate()
        XCTAssertTrue(satisfied)
    }
}
