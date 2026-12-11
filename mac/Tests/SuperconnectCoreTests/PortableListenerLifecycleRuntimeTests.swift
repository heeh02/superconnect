import XCTest
@testable import SuperconnectCore

final class PortableListenerLifecycleRuntimeTests: XCTestCase {
    func testEndpointReplacementRejectsStaleBindAndStopsCurrentAttempt() throws {
        try requirePortableCore()
        let endpointA = try XCTUnwrap(PortableListenerEndpointGeneration(rawValue: 10))
        let endpointB = try XCTUnwrap(PortableListenerEndpointGeneration(rawValue: 11))
        let staleAttempt = try XCTUnwrap(PortableListenerAttemptID(rawValue: 1))
        let replacementAttempt = try XCTUnwrap(PortableListenerAttemptID(rawValue: 2))

        let runtime = try PortableListenerLifecycleRuntime(
            configuration: .init(
                wiredEnabled: false,
                retryDelaysMs: [10, 20, 40],
                firstOperationID: 1
            )
        )

        XCTAssertEqual(try runtime.apply(.wirelessEndpointAvailable(endpointA)), [])
        XCTAssertEqual(
            try runtime.apply(.appStarted),
            [
                .status(.init(status: .appStarted)),
                .startListener(
                    route: .wireless,
                    endpointGeneration: endpointA,
                    attemptID: staleAttempt
                ),
                .status(.init(
                    route: .wireless,
                    status: .binding,
                    endpointGeneration: endpointA,
                    attemptID: staleAttempt
                )),
            ]
        )
        XCTAssertEqual(
            try runtime.apply(.wirelessEndpointChanged(endpointB)),
            [
                .stopListener(route: .wireless, attemptID: staleAttempt),
                .startListener(
                    route: .wireless,
                    endpointGeneration: endpointB,
                    attemptID: replacementAttempt
                ),
                .status(.init(
                    route: .wireless,
                    status: .binding,
                    endpointGeneration: endpointB,
                    attemptID: replacementAttempt
                )),
            ]
        )
        XCTAssertEqual(try runtime.apply(.bindSucceeded(route: .wireless, attemptID: staleAttempt)), [])

        let failed = try runtime.apply(.bindFailed(route: .wireless, attemptID: replacementAttempt))
        guard case .armTimer(.wireless, let retryToken, 10) = failed.first else {
            return XCTFail("current bind failure must arm the first bounded retry")
        }
        XCTAssertEqual(
            failed,
            [
                .armTimer(route: .wireless, token: retryToken, delayMs: 10),
                .status(.init(
                    route: .wireless,
                    status: .retryScheduled,
                    endpointGeneration: endpointB,
                    retryToken: retryToken,
                    delayMs: 10,
                    backoffStep: 1
                )),
            ]
        )

        let staleTimer = try XCTUnwrap(PortableListenerTimerToken(rawValue: 2))
        XCTAssertEqual(try runtime.apply(.timerFired(route: .wireless, token: staleTimer)), [])
        let retried = try runtime.apply(.timerFired(route: .wireless, token: retryToken))
        guard case .startListener(.wireless, endpointB, let retryAttempt) = retried.first else {
            return XCTFail("current retry token must start the retained endpoint")
        }
        XCTAssertEqual(
            try runtime.apply(.bindSucceeded(route: .wireless, attemptID: retryAttempt)),
            [.status(.init(
                route: .wireless,
                status: .listening,
                endpointGeneration: endpointB,
                attemptID: retryAttempt
            ))]
        )
        XCTAssertEqual(
            try runtime.apply(.appStopped),
            [
                .stopListener(route: .wireless, attemptID: retryAttempt),
                .status(.init(route: .wireless, status: .routeStopped)),
                .status(.init(status: .appStopped)),
            ]
        )
        XCTAssertEqual(try runtime.apply(.appStopped), [])
        XCTAssertEqual(
            try runtime.snapshot(),
            .init(
                running: false,
                wiredEnabled: false,
                wirelessObservationGeneration: endpointB,
                wirelessEndpointGeneration: endpointB,
                wired: .init(phase: .stopped),
                wireless: .init(phase: .stopped, endpointGeneration: endpointB),
                nextOperationID: 5
            )
        )
    }

    func testConfigurationAndIdentifiersRejectInvalidValues() throws {
        XCTAssertNil(PortableListenerEndpointGeneration(rawValue: 0))
        XCTAssertNil(PortableListenerAttemptID(rawValue: 0))
        XCTAssertNil(PortableListenerTimerToken(rawValue: 0))
        XCTAssertThrowsError(try PortableListenerLifecycleConfiguration(
            wiredEnabled: true,
            retryDelaysMs: [],
            firstOperationID: 1
        ))
        XCTAssertThrowsError(try PortableListenerLifecycleConfiguration(
            wiredEnabled: true,
            retryDelaysMs: [20, 10],
            firstOperationID: 1
        ))
        XCTAssertThrowsError(try PortableListenerLifecycleConfiguration(
            wiredEnabled: true,
            retryDelaysMs: [10],
            firstOperationID: 0
        ))
    }

    private func requirePortableCore() throws {
        guard PortableListenerLifecycleRuntime.usesPortableCore else {
            throw XCTSkip("active Rust listener ABI is disabled for this package invocation")
        }
        XCTAssertTrue(PortableListenerLifecycleRuntime.hasActiveABI)
    }
}
