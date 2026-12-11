import XCTest
@testable import SuperconnectCore

final class PortableAdmissionRuntimeTests: XCTestCase {
    func testFirstAuthenticatedOwnerWinsAndReleaseKindsStayDistinct() throws {
        try requirePortableCore()
        let first = try XCTUnwrap(PortableAdmissionOwnerID(rawValue: 101))
        let winner = try XCTUnwrap(PortableAdmissionOwnerID(rawValue: 202))
        let runtime = try PortableAdmissionRuntime(configuration: .init(maxPending: 2))

        let firstAccepted = try runtime.apply(.accepted(owner: first))
        let winnerAccepted = try runtime.apply(.accepted(owner: winner))
        guard case .armTimer(first, let firstToken, .authentication, 10_000) = firstAccepted.first,
              case .armTimer(winner, let winnerToken, .authentication, 10_000) = winnerAccepted.first else {
            return XCTFail("accepted owners must remain pending behind authentication timers")
        }
        XCTAssertEqual(try runtime.apply(.accepted(owner: first)), [])
        XCTAssertEqual(
            try runtime.apply(.authenticated(owner: winner)),
            [.cancelTimer(owner: winner, token: winnerToken), .claim(owner: winner)]
        )
        XCTAssertEqual(
            try runtime.snapshot(),
            .init(activeOwner: winner, pendingCount: 1, maxPending: 2)
        )
        XCTAssertEqual(
            try runtime.apply(.authenticated(owner: first)),
            [.cancelTimer(owner: first, token: firstToken), .rejectBusy(owner: first)]
        )
        XCTAssertEqual(try runtime.apply(.closed(owner: first)), [])
        XCTAssertEqual(
            try runtime.apply(.closed(owner: winner)),
            [.activeReleased(owner: winner)]
        )
        XCTAssertEqual(
            try runtime.snapshot(),
            .init(activeOwner: nil, pendingCount: 0, maxPending: 2)
        )
    }

    func testTimeoutRequiresCurrentTokenAndReleasesOnlyPendingOwner() throws {
        try requirePortableCore()
        let owner = try XCTUnwrap(PortableAdmissionOwnerID(rawValue: 303))
        let staleToken = try XCTUnwrap(PortableAdmissionTimerToken(rawValue: 1))
        let runtime = try PortableAdmissionRuntime(configuration: .init(maxPending: 1))

        XCTAssertEqual(
            try runtime.apply(.accepted(owner: owner)),
            [.armTimer(owner: owner, token: staleToken, kind: .authentication, timeoutMs: 10_000)]
        )
        let prompted = try runtime.apply(.pairingPrompt(owner: owner))
        guard case .armTimer(owner, let pairingToken, .pairing, 75_000) = prompted.last else {
            return XCTFail("pairing must replace the authentication timer")
        }
        XCTAssertEqual(
            prompted,
            [
                .cancelTimer(owner: owner, token: staleToken),
                .armTimer(owner: owner, token: pairingToken, kind: .pairing, timeoutMs: 75_000),
            ]
        )
        XCTAssertEqual(try runtime.apply(.timedOut(owner: owner, token: staleToken)), [])
        XCTAssertEqual(
            try runtime.apply(.timedOut(owner: owner, token: pairingToken)),
            [.close(owner: owner), .pendingReleased(owner: owner)]
        )
        XCTAssertEqual(
            try runtime.snapshot(),
            .init(activeOwner: nil, pendingCount: 0, maxPending: 1)
        )
    }

    func testConfigurationAndIdentifiersRejectInvalidValues() throws {
        XCTAssertNil(PortableAdmissionOwnerID(rawValue: 0))
        XCTAssertNil(PortableAdmissionTimerToken(rawValue: 0))
        XCTAssertThrowsError(try PortableAdmissionConfiguration(maxPending: 0))
        XCTAssertThrowsError(try PortableAdmissionConfiguration(maxPending: 65))
    }

    private func requirePortableCore() throws {
        guard PortableAdmissionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust admission ABI is disabled for this package invocation")
        }
        XCTAssertTrue(PortableAdmissionRuntime.hasActiveABI)
    }
}
