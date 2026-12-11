import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacReceiverTransportRuntimeTests: XCTestCase {
    private final class Observations {
        var events: [MacReceiverTransportEvent] = []
        var received: [(MacReceiverTransportOwnerID, Data)] = []
        var wireFrames: [(MacReceiverTransportOwnerID, MacReceiverWireFrame)] = []
        var sends: [(MacReceiverTransportOwnerID, MacReceiverTransportSendResult)] = []
    }

    private struct Harness {
        let runtime: MacReceiverTransportRuntime
        let sockets: FakeReceiverTransportSocketDriver
        let timers: FakeReceiverTransportTimerDriver
        let observations: Observations
    }

    func testPendingOwnerRequiresExplicitAuthenticationAndTagsIO() throws {
        let harness = try makeHarness(maxPending: 2)
        startWired(harness)
        let socket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        let owner = try firstPendingOwner(harness)

        socket.reportReady()
        socket.reportReceived(FrameCodec.encode(channel: .control, payload: Data([0x53, 0x43, 0x01])))
        harness.runtime.waitUntilIdleForTesting()

        var state = snapshot(harness.runtime)
        XCTAssertNil(state.admission.activeOwner)
        XCTAssertEqual(state.admission.pendingCount, 1)
        XCTAssertEqual(state.clients[owner], .pending)
        XCTAssertTrue(harness.observations.events.contains(.clientReady(owner: owner)))
        XCTAssertTrue(harness.observations.received.isEmpty)
        XCTAssertEqual(harness.observations.wireFrames.first?.0, owner)
        XCTAssertEqual(
            harness.observations.wireFrames.first?.1,
            .control(flags: 0, payload: Data([0x53, 0x43, 0x01]))
        )

        XCTAssertEqual(command { done in
            harness.runtime.pairingPrompted(for: owner, completion: done)
        }, .applied)
        XCTAssertTrue(harness.observations.events.contains(.clientPairingPrompted(owner: owner)))
        XCTAssertEqual(harness.timers.admissionKeys().count, 1)

        XCTAssertEqual(command { done in
            harness.runtime.authenticationCompleted(for: owner, completion: done)
        }, .applied)
        state = snapshot(harness.runtime)
        XCTAssertEqual(state.admission.activeOwner?.rawValue, owner.rawValue)
        XCTAssertEqual(state.clients[owner], .active)
        XCTAssertTrue(harness.observations.events.contains(.clientClaimedActive(owner: owner)))
        XCTAssertTrue(harness.timers.admissionKeys().isEmpty)

        let payload = Data([0x90, 0x91])
        harness.runtime.send(payload, to: owner)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(socket.sent, [payload])
        XCTAssertEqual(harness.observations.sends.first?.0, owner)
        XCTAssertEqual(harness.observations.sends.first?.1, .sent)

        XCTAssertEqual(command { done in
            harness.runtime.release(owner: owner, completion: done)
        }, .applied)
        XCTAssertTrue(harness.observations.events.contains(.activeClientReleased(owner: owner)))
        XCTAssertTrue(snapshot(harness.runtime).clients.isEmpty)
    }

    func testCapacityAndBusyRejectionsComeFromPortableAdmission() throws {
        let harness = try makeHarness(maxPending: 1)
        startWired(harness)
        let firstSocket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        let owner = try firstPendingOwner(harness)

        let capacitySocket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(capacitySocket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains { event in
            if case .clientRejected(_, .capacity) = event { return true }
            return false
        })

        firstSocket.reportReady()
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(command { done in
            harness.runtime.authenticationCompleted(for: owner, completion: done)
        }, .applied)

        let busySocket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(busySocket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains { event in
            if case .clientRejected(_, .busy) = event { return true }
            return false
        })
        XCTAssertEqual(snapshot(harness.runtime).admission.activeOwner?.rawValue, owner.rawValue)
    }

    func testAuthenticationTimeoutClosesOnlyPendingOwner() throws {
        let harness = try makeHarness(maxPending: 1)
        startWired(harness)
        let socket = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        let owner = try firstPendingOwner(harness)
        let key = try XCTUnwrap(harness.timers.admissionKeys().first)

        harness.timers.fire(key)
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(socket.closeCount, 1)
        XCTAssertTrue(harness.observations.events.contains(.pendingClientReleased(owner: owner)))
        let state = snapshot(harness.runtime)
        XCTAssertTrue(state.clients.isEmpty)
        XCTAssertEqual(state.admission.pendingCount, 0)
        XCTAssertNil(state.admission.activeOwner)
    }

    func testListenerFailureUsesRustRetryTokenAndNewAttempt() throws {
        let harness = try makeHarness(maxPending: 1)
        harness.runtime.start()
        harness.runtime.waitUntilIdleForTesting()
        let first = try XCTUnwrap(harness.sockets.listenerAttempt(.wired))

        harness.sockets.reportListenerFailure(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        let timer = try XCTUnwrap(harness.timers.keys().first)
        harness.timers.fire(timer)
        harness.runtime.waitUntilIdleForTesting()

        let second = try XCTUnwrap(harness.sockets.listenerAttempt(.wired))
        XCTAssertNotEqual(first, second)
        XCTAssertTrue(harness.observations.events.contains { event in
            if case .listenerIssue(.wired, "bind") = event { return true }
            return false
        })
    }

    func testOwnerIdentifierExhaustionFailsClosed() throws {
        let harness = try makeHarness(maxPending: 2, firstOwnerID: UInt64.max)
        startWired(harness)
        let first = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(snapshot(harness.runtime).clients.count, 1)

        let rejected = harness.sockets.accept(route: .wired)
        harness.runtime.waitUntilIdleForTesting()

        XCTAssertEqual(first.closeCount, 1)
        XCTAssertEqual(rejected.closeCount, 1)
        XCTAssertTrue(snapshot(harness.runtime).failedClosed)
        XCTAssertTrue(harness.observations.events.contains(.fatalFailure(.identifierSpaceExhausted)))
    }

    func testConstructionRequiresActivePortableCore() throws {
        let configuration = try MacReceiverTransportConfiguration(
            wired: .init(port: 0, networkScope: .allInterfaces),
            wireless: nil
        )
        if PortableListenerLifecycleRuntime.usesPortableCore && PortableAdmissionRuntime.usesPortableCore {
            XCTAssertNoThrow(try MacReceiverTransportRuntime(configuration: configuration))
        } else {
            XCTAssertThrowsError(try MacReceiverTransportRuntime(configuration: configuration)) {
                guard case MacReceiverTransportFailure.portableCoreUnavailable = $0 else {
                    return XCTFail("unexpected failure: \($0)")
                }
            }
        }
    }

    func testWirelessBonjourContractUsesStandardTypeAndPortAndStopsWithListener() throws {
        XCTAssertEqual(MacReceiverBonjourContract.serviceName, "Superconnect Mac")
        XCTAssertEqual(MacReceiverBonjourContract.serviceType, "_superconnect._tcp")

        let harness = try makeHarness(
            maxPending: 1,
            wireless: .init(
                port: MacReceiverTransportConfiguration.standardWirelessPort,
                networkScope: .automatic
            )
        )
        let generation = try XCTUnwrap(
            PortableListenerEndpointGeneration(rawValue: 1)
        )
        harness.runtime.start()
        harness.runtime.waitUntilIdleForTesting()
        harness.runtime.wirelessEndpointAvailable(generation)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertNotNil(harness.sockets.listenerAttempt(.wireless))

        harness.sockets.reportListenerReady(
            route: .wireless,
            port: MacReceiverTransportConfiguration.standardWirelessPort
        )
        harness.runtime.waitUntilIdleForTesting()
        let socket = harness.sockets.accept(route: .wireless)
        harness.runtime.waitUntilIdleForTesting()
        XCTAssertEqual(snapshot(harness.runtime).clients.count, 1)

        let stopped = expectation(description: "wireless listener stopped")
        harness.runtime.stop { stopped.fulfill() }
        wait(for: [stopped], timeout: 2)
        harness.runtime.waitUntilIdleForTesting()

        let state = snapshot(harness.runtime)
        XCTAssertFalse(state.listener.running)
        XCTAssertEqual(state.listener.wireless.phase, .stopped)
        XCTAssertTrue(state.clients.isEmpty)
        XCTAssertEqual(socket.closeCount, 1)
        XCTAssertEqual(harness.sockets.stoppedAllCount, 1)
    }

    private func makeHarness(
        maxPending: UInt32,
        firstOwnerID: UInt64 = 1,
        wireless: MacReceiverListenerConfiguration? = nil
    ) throws -> Harness {
        let observations = Observations()
        var socketDriver: FakeReceiverTransportSocketDriver?
        var timerDriver: FakeReceiverTransportTimerDriver?
        let configuration = try MacReceiverTransportConfiguration(
            wired: .init(port: 0, networkScope: .allInterfaces),
            wireless: wireless,
            maximumPendingClients: maxPending,
            retryDelaysMs: [5, 10],
            firstOwnerID: firstOwnerID
        )
        let runtime = try MacReceiverTransportRuntime(
            configuration: configuration,
            callbacks: .init(
                onEvent: { observations.events.append($0) },
                onReceive: { observations.received.append(($0, $1)) },
                onWireFrame: { observations.wireFrames.append(($0, $1)) },
                onSendCompleted: { observations.sends.append(($0, $1)) }
            ),
            socketDriverFactory: { queue in
                let value = FakeReceiverTransportSocketDriver(queue: queue)
                socketDriver = value
                return value
            },
            timerDriverFactory: { queue in
                let value = FakeReceiverTransportTimerDriver(queue: queue)
                timerDriver = value
                return value
            }
        )
        return Harness(
            runtime: runtime,
            sockets: try XCTUnwrap(socketDriver),
            timers: try XCTUnwrap(timerDriver),
            observations: observations
        )
    }

    private func startWired(_ harness: Harness) {
        harness.runtime.start()
        harness.runtime.waitUntilIdleForTesting()
        harness.sockets.reportListenerReady(route: .wired)
        harness.runtime.waitUntilIdleForTesting()
    }

    private func firstPendingOwner(_ harness: Harness) throws -> MacReceiverTransportOwnerID {
        try XCTUnwrap(harness.observations.events.compactMap { event in
            guard case .pendingClientAccepted(let owner, _) = event else { return nil }
            return owner
        }.first)
    }

    private func snapshot(_ runtime: MacReceiverTransportRuntime) -> MacReceiverTransportSnapshot {
        let ready = expectation(description: "transport snapshot")
        var value: MacReceiverTransportSnapshot?
        runtime.snapshot { value = $0; ready.fulfill() }
        wait(for: [ready], timeout: 2)
        return try! XCTUnwrap(value)
    }

    private func command(
        _ body: (@escaping (MacReceiverTransportCommandResult) -> Void) -> Void
    ) -> MacReceiverTransportCommandResult {
        let ready = expectation(description: "transport command")
        var value: MacReceiverTransportCommandResult?
        body { value = $0; ready.fulfill() }
        wait(for: [ready], timeout: 2)
        return try! XCTUnwrap(value)
    }
}
