import XCTest
@testable import SuperconnectCore

final class PortableInputOwnershipRuntimeTests: XCTestCase {
    func testRemoteOwnershipLifecycleUsesTypedEffects() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        let runtime = PortableInputOwnershipRuntime(firstActionID: 10)

        XCTAssertEqual(runtime.apply(.begin(generation: 7)), [
            .installDriver(generation: 7, driverOperationID: 10),
            .ownershipChanged(generation: 7, state: .arming),
        ])
        XCTAssertEqual(runtime.apply(.driverReady(generation: 7, driverOperationID: 10)), [
            .ownershipChanged(generation: 7, state: .remote),
        ])
        XCTAssertEqual(runtime.apply(.input(generation: 7, sequence: 1, kind: .pointer)), [
            .forwardInput(generation: 7, sequence: 1, kind: .pointer),
        ])

        XCTAssertEqual(runtime.apply(.connectionLost(generation: 7)), [
            .sendRemoteReset(generation: 7, remoteResetID: 11),
            .releaseDriver(generation: 7, driverOperationID: 10),
            .ownershipChanged(generation: 7, state: .releasing),
        ])
        XCTAssertEqual(runtime.apply(.resetSendSettled(
            generation: 7,
            remoteResetID: 11,
            outcome: .transportUnavailable
        )), [])
        XCTAssertEqual(runtime.apply(.driverReleased(generation: 7, driverOperationID: 10)), [
            .ownershipChanged(generation: 7, state: .local),
        ])
        XCTAssertEqual(runtime.snapshot(), PortableInputOwnershipSnapshot(state: .local, generation: nil))
    }

    func testStaleGenerationCannotForwardInputOrReleaseCurrentDriver() {
        guard PortableInputOwnershipRuntime.usesPortableCore else { return }
        let runtime = PortableInputOwnershipRuntime(firstActionID: 1)
        _ = runtime.apply(.begin(generation: 20))
        _ = runtime.apply(.driverReady(generation: 20, driverOperationID: 1))

        XCTAssertEqual(runtime.apply(.input(generation: 19, sequence: 1, kind: .key)), [])
        XCTAssertEqual(runtime.apply(.connectionLost(generation: 19)), [])
        XCTAssertEqual(runtime.snapshot(), PortableInputOwnershipSnapshot(state: .remote, generation: 20))
    }
}
