import Foundation
import SuperconnectCore
import XCTest
@testable import superconnect_app_standard

private final class FakeConnectionPathObserver: ConnectionPathObserving {
    private let lock = NSLock()
    private var handler: ((ConnectionPathStatus) -> Void)?

    func start(_ handler: @escaping (ConnectionPathStatus) -> Void) {
        lock.lock(); self.handler = handler; lock.unlock()
    }

    func cancel() { lock.lock(); handler = nil; lock.unlock() }

    func emit(_ status: ConnectionPathStatus) {
        lock.lock(); let callback = handler; lock.unlock()
        callback?(status)
    }
}

private actor FrozenRecoveryClock: RetryClock {
    private(set) var scheduled: [TimeInterval] = []

    func sleep(for seconds: TimeInterval) async {
        scheduled.append(seconds)
        do { try await Task.sleep(nanoseconds: 3_600_000_000_000) }
        catch { return }
    }
}

private final class EndpointBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Endpoint?

    init(_ value: Endpoint?) { self.value = value }
    func set(_ value: Endpoint?) { lock.lock(); self.value = value; lock.unlock() }
    func get() -> Endpoint? { lock.lock(); defer { lock.unlock() }; return value }
}

private final class RecoveryRecord: @unchecked Sendable {
    private let lock = NSLock()
    private var openedStorage: [Endpoint] = []
    private var invalidationsStorage = 0

    func opened(_ endpoint: Endpoint) { lock.lock(); openedStorage.append(endpoint); lock.unlock() }
    func invalidated() { lock.lock(); invalidationsStorage += 1; lock.unlock() }
    var openedEndpoints: [Endpoint] { lock.lock(); defer { lock.unlock() }; return openedStorage }
    var invalidations: Int { lock.lock(); defer { lock.unlock() }; return invalidationsStorage }
}

private final class WeakRecoveryDriver {
    weak var value: MacConnectionRecoveryDriver?
}

private final class RecoveryHarness {
    let endpoint: EndpointBox
    let path = FakeConnectionPathObserver()
    let record = RecoveryRecord()
    let queue = DispatchQueue(label: "test.mac.connection.recovery")
    private let weakDriver = WeakRecoveryDriver()
    private let clock = FrozenRecoveryClock()
    private(set) var driver: MacConnectionRecoveryDriver!

    init(endpoint: Endpoint?, isWireless: Bool = true) throws {
        self.endpoint = EndpointBox(endpoint)
        let endpointBox = self.endpoint
        let record = self.record
        let weakDriver = self.weakDriver
        let source = ConnectionRecoverySource(
            isWireless: isWireless,
            refreshEndpoint: { endpointBox.get() },
            openEndpoint: { endpoint in
                record.opened(endpoint)
                switch endpoint {
                case .tcp(let host, let port): return .ready(.dial(host: host, port: port))
                case .wiredHdc, .wiredAdb: return .ready(.dial(host: "127.0.0.1", port: 50_001))
                }
            })
        let hooks = MacConnectionRecoveryDriver.Hooks(
            dispatch: { [queue] work in queue.async(execute: work) },
            openSession: { _, attempt, _ in weakDriver.value?.dialSucceeded(attempt) },
            cancelAttempt: { _ in }, closeSession: { _ in }, recovering: { _ in },
            connected: { _ in }, terminal: { _, _ in },
            invalidateRouteCache: { record.invalidated() }, log: { _ in })
        driver = try MacConnectionRecoveryDriver(
            source: source, clock: clock, pathObserverFactory: { [path] in path },
            firstRequestID: 1, firstEndpointID: 1, hooks: hooks)
        weakDriver.value = driver
    }

    func start() { queue.sync { driver.start() } }
    func emit(_ status: ConnectionPathStatus = .available(defaultRouteReady: true)) {
        path.emit(status)
    }
    func disconnect() { queue.sync { driver.disconnect() } }
    func scheduledTimers() async -> [TimeInterval] { await clock.scheduled }
}

final class MacConnectionRecoveryDriverTests: XCTestCase {
    private let a = Endpoint.tcp(host: "192.168.1.23", port: 8_888)
    private let b = Endpoint.tcp(host: "10.8.69.185", port: 8_888)

    func testTwentyPathCyclesUseOnlyCurrentGenerationEndpoint() async throws {
        let harness = try RecoveryHarness(endpoint: a)
        harness.start()
        harness.emit()
        await eventually { harness.record.openedEndpoints == [self.a] }

        for cycle in 1...20 {
            let expected = cycle.isMultiple(of: 2) ? a : b
            harness.endpoint.set(expected)
            harness.emit()
            await eventually { harness.record.openedEndpoints.count == cycle + 1 }
            XCTAssertEqual(harness.record.openedEndpoints.last, expected)
        }
        XCTAssertEqual(harness.record.invalidations, 21)
        let timers = await harness.scheduledTimers()
        XCTAssertTrue(timers.contains(120))
        harness.disconnect()
    }

    func testSameEndpointNewPathGenerationRedials() async throws {
        let harness = try RecoveryHarness(endpoint: a)
        harness.start(); harness.emit()
        await eventually { harness.record.openedEndpoints.count == 1 }
        harness.emit()
        await eventually { harness.record.openedEndpoints.count == 2 }
        XCTAssertEqual(harness.record.openedEndpoints, [a, a])
        harness.disconnect()
    }

    func testEndpointDisappearsWithoutFallingBackAndCancelStopsAllDialing() async throws {
        let harness = try RecoveryHarness(endpoint: a)
        harness.start(); harness.emit()
        await eventually { harness.record.openedEndpoints == [self.a] }
        harness.endpoint.set(b); harness.emit()
        await eventually { harness.record.openedEndpoints == [self.a, self.b] }

        harness.endpoint.set(nil); harness.emit()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(harness.record.openedEndpoints, [a, b])
        harness.disconnect()
        harness.endpoint.set(a); harness.emit()
        try? await Task.sleep(nanoseconds: 30_000_000)
        XCTAssertEqual(harness.record.openedEndpoints, [a, b])
    }

    func testTwoDevicesKeepRecoveryStateIsolated() async throws {
        let first = try RecoveryHarness(endpoint: a)
        let secondEndpoint = Endpoint.tcp(host: "172.16.0.9", port: 9_001)
        let second = try RecoveryHarness(endpoint: secondEndpoint)
        first.start(); second.start(); first.emit(); second.emit()
        await eventually {
            first.record.openedEndpoints.count == 1 && second.record.openedEndpoints.count == 1
        }
        XCTAssertEqual(first.record.openedEndpoints, [a])
        XCTAssertEqual(second.record.openedEndpoints, [secondEndpoint])
        first.disconnect(); second.disconnect()
    }

    func testWiredStableBridgeStillConnectsWithoutPathMonitor() async throws {
        let endpoint = Endpoint.wiredHdc(serial: "SERIAL-1", port: 8_888)
        let harness = try RecoveryHarness(endpoint: endpoint, isWireless: false)
        harness.start()
        await eventually { harness.record.openedEndpoints == [endpoint] }
        harness.emit(.unavailable) // no observer was started, so this has no effect
        try? await Task.sleep(nanoseconds: 10_000_000)
        XCTAssertEqual(harness.record.openedEndpoints, [endpoint])
        harness.disconnect()
    }

    func testSameInterfacePathDeliveriesAlwaysAdvanceAfterBaseline() {
        var tracker = WirelessPathGenerationTracker()
        XCTAssertFalse(tracker.observePathDelivery())
        for _ in 0..<20 { XCTAssertTrue(tracker.observePathDelivery()) }
        tracker.reset()
        XCTAssertFalse(tracker.observePathDelivery())
    }

    private func eventually(
        timeout: TimeInterval = 2,
        _ predicate: @escaping () -> Bool
    ) async {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        while !predicate(), ProcessInfo.processInfo.systemUptime < deadline {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(predicate())
    }
}
