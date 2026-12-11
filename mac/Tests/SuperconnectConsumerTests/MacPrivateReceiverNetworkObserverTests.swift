import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverNetworkObserverTests: XCTestCase {
    func testDistinctViableDeliveriesAdvanceGenerationWithoutPathFingerprinting() throws {
        let owner = ManualReceiverNetworkSerialOwner()
        let monitor = FakeReceiverNetworkPathMonitor()
        var events = [MacPrivateReceiverWirelessEndpointEvent]()
        let observer = MacPrivateReceiverNetworkObserver(
            firstEndpointGeneration: generation(7),
            owner: owner,
            monitor: monitor,
            onEvent: { events.append($0) }
        )

        observer.start()
        observer.start()
        owner.drain()
        XCTAssertEqual(monitor.startCount, 1)

        // A repeated delivery of one observation is idempotent.
        monitor.emit(sequence: 11, viable: true)
        monitor.emit(sequence: 11, viable: true)
        owner.drain()
        XCTAssertEqual(events, [.wirelessEndpointAvailable(generation(7))])

        // A fresh NWPath delivery is a new network fact even when its visible interface/address
        // would look identical. The platform driver deliberately carries no path fingerprint.
        monitor.emit(sequence: 12, viable: true)
        monitor.emit(sequence: 12, viable: true)
        owner.drain()
        XCTAssertEqual(events, [
            .wirelessEndpointAvailable(generation(7)),
            .wirelessEndpointChanged(generation(8)),
        ])

        monitor.emit(sequence: 13, viable: false)
        monitor.emit(sequence: 14, viable: true)
        owner.drain()
        XCTAssertEqual(events, [
            .wirelessEndpointAvailable(generation(7)),
            .wirelessEndpointChanged(generation(8)),
            .wirelessEndpointUnavailable(generation(9)),
            .wirelessEndpointAvailable(generation(10)),
        ])
    }

    func testStaleObservationAndGenerationOverflowFailClosed() throws {
        let owner = ManualReceiverNetworkSerialOwner()
        let monitor = FakeReceiverNetworkPathMonitor()
        var events = [MacPrivateReceiverWirelessEndpointEvent]()
        let observer = MacPrivateReceiverNetworkObserver(
            firstEndpointGeneration: generation(UInt64.max),
            owner: owner,
            monitor: monitor,
            onEvent: { events.append($0) }
        )
        observer.start()
        owner.drain()

        monitor.emit(sequence: 20, viable: true)
        monitor.emit(sequence: 19, viable: false)
        monitor.emit(sequence: 21, viable: true)
        owner.drain()

        XCTAssertEqual(events, [
            .wirelessEndpointAvailable(generation(UInt64.max)),
        ])
    }

    func testStopIsIdempotentAndSuppressesLateMonitorCallbacks() throws {
        let owner = ManualReceiverNetworkSerialOwner()
        let monitor = FakeReceiverNetworkPathMonitor()
        var events = [MacPrivateReceiverWirelessEndpointEvent]()
        let observer = MacPrivateReceiverNetworkObserver(
            firstEndpointGeneration: generation(1),
            owner: owner,
            monitor: monitor,
            onEvent: { events.append($0) }
        )
        observer.start()
        owner.drain()
        let lateHandler = try XCTUnwrap(monitor.installedHandlers.first)

        observer.stop()
        observer.stop()
        owner.drain()
        XCTAssertEqual(monitor.cancelCount, 1)

        lateHandler(.init(sequence: 1, viability: .viable))
        monitor.emit(sequence: 2, viable: true)
        owner.drain()
        XCTAssertTrue(events.isEmpty)

        observer.start()
        owner.drain()
        XCTAssertEqual(monitor.startCount, 1, "a cancelled monitor owns one terminal lifetime")
    }

    @MainActor
    func testServiceAdapterMapsOnlyTheThreeWirelessCommands() {
        let target = FakeReceiverWirelessEndpointTarget()
        let adapter = MacPrivateReceiverWirelessServiceAdapter(target: target)

        adapter.receive(.wirelessEndpointAvailable(generation(31)))
        adapter.receive(.wirelessEndpointChanged(generation(32)))
        adapter.receive(.wirelessEndpointUnavailable(generation(33)))

        XCTAssertEqual(target.available, [generation(31)])
        XCTAssertEqual(target.changed, [generation(32)])
        XCTAssertEqual(target.unavailable, [generation(33)])
    }

    private func generation(_ rawValue: UInt64) -> PortableListenerEndpointGeneration {
        PortableListenerEndpointGeneration(rawValue: rawValue)!
    }
}

private final class ManualReceiverNetworkSerialOwner: MacPrivateReceiverNetworkSerialOwning {
    private var pending = [() -> Void]()

    func enqueue(_ operation: @escaping () -> Void) {
        pending.append(operation)
    }

    func drain() {
        while !pending.isEmpty {
            pending.removeFirst()()
        }
    }
}

private final class FakeReceiverNetworkPathMonitor: MacPrivateReceiverNetworkPathMonitoring {
    var installedHandlers = [(MacPrivateReceiverNetworkPathObservation) -> Void]()
    var startCount = 0
    var cancelCount = 0
    private var currentHandler: ((MacPrivateReceiverNetworkPathObservation) -> Void)?

    func start(
        handler: @escaping (MacPrivateReceiverNetworkPathObservation) -> Void
    ) {
        startCount += 1
        currentHandler = handler
        installedHandlers.append(handler)
    }

    func cancel() {
        cancelCount += 1
        currentHandler = nil
    }

    func emit(sequence: UInt64, viable: Bool) {
        currentHandler?(.init(
            sequence: sequence,
            viability: viable ? .viable : .unavailable
        ))
    }
}

@MainActor
private final class FakeReceiverWirelessEndpointTarget:
    MacPrivateReceiverWirelessEndpointAccepting {
    var available = [PortableListenerEndpointGeneration]()
    var changed = [PortableListenerEndpointGeneration]()
    var unavailable = [PortableListenerEndpointGeneration]()

    func wirelessEndpointAvailable(_ generation: PortableListenerEndpointGeneration) {
        available.append(generation)
    }

    func wirelessEndpointChanged(_ generation: PortableListenerEndpointGeneration) {
        changed.append(generation)
    }

    func wirelessEndpointUnavailable(_ generation: PortableListenerEndpointGeneration) {
        unavailable.append(generation)
    }
}
