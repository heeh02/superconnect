import CoreGraphics
import XCTest
@testable import SuperconnectPrivateMirrorPrimary

final class PrimaryDisplayTopologyTests: XCTestCase {
    func testPromotionTranslatesEveryDisplayAndRestoresExactApplicationTopology() throws {
        let platform = configuredPlatform()

        let token = try activeToken(
            from: PrimaryDisplayController.promote(displayID: 42, using: platform)
        )

        XCTAssertEqual(platform.calls, [
            .begin(1),
            .configure(1, 7, CGPoint(x: -1_440, y: 0)),
            .configure(1, 42, .zero),
            .configure(1, 99, CGPoint(x: 1_920, y: 0)),
            .complete(1, .application),
        ])
        XCTAssertEqual(token.promotedDisplay, 42)
        XCTAssertEqual(platform.mainDisplay, 42)
        XCTAssertEqual(platform.bounds[7]?.origin, CGPoint(x: -1_440, y: 0))
        XCTAssertEqual(platform.bounds[42]?.origin, .zero)
        XCTAssertEqual(platform.bounds[99]?.origin, CGPoint(x: 1_920, y: 0))

        try restore(token, using: platform)

        XCTAssertEqual(Array(platform.calls.suffix(5)), [
            .begin(2),
            .configure(2, 7, .zero),
            .configure(2, 42, CGPoint(x: 1_440, y: 0)),
            .configure(2, 99, CGPoint(x: 3_360, y: 0)),
            .complete(2, .application),
        ])
        XCTAssertEqual(platform.mainDisplay, 7)
        XCTAssertEqual(platform.bounds[7]?.origin, .zero)
        XCTAssertEqual(platform.bounds[42]?.origin, CGPoint(x: 1_440, y: 0))
        XCTAssertEqual(platform.bounds[99]?.origin, CGPoint(x: 3_360, y: 0))
    }

    func testMirroredOrInvalidTopologyFailsBeforeBeginningMutation() {
        let mirrored = configuredPlatform()
        mirrored.mirrored.insert(99)
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: mirrored),
            equals: .mirroredTopologyUnsupported
        )
        XCTAssertTrue(mirrored.calls.isEmpty)

        let invalid = configuredPlatform()
        invalid.bounds[99] = CGRect(x: 3_360, y: 0, width: 0, height: 1_080)
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: invalid),
            equals: .invalidDisplayGeometry
        )
        XCTAssertTrue(invalid.calls.isEmpty)

        let absent = configuredPlatform()
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 123, using: absent),
            equals: .targetUnavailable
        )
        XCTAssertTrue(absent.calls.isEmpty)
    }

    func testUnstableMainOrBoundsCannotCreateMixedRestoreToken() {
        let changingBounds = configuredPlatform()
        changingBounds.mutateBoundsAfterReadCalls = [3]
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: changingBounds),
            equals: .snapshotUnavailable
        )
        XCTAssertTrue(changingBounds.calls.isEmpty)

        let changingMain = configuredPlatform()
        changingMain.mainAfterRead[1] = 42
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: changingMain),
            equals: .snapshotUnavailable
        )
        XCTAssertTrue(changingMain.calls.isEmpty)
    }

    func testPromotionBeginAndConfigureFailuresCancelExactlyWhenRequired() {
        let begin = configuredPlatform()
        begin.failBeginCalls = [1]
        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: begin),
            equals: .beginPromotion
        )
        XCTAssertEqual(begin.calls, [.begin(1)])

        for failedConfigureCall in 1 ... 3 {
            let platform = configuredPlatform()
            platform.failConfigureCalls = [failedConfigureCall]
            assertPromotionFailure(
                PrimaryDisplayController.promote(displayID: 42, using: platform),
                equals: .configurePromotion
            )
            XCTAssertEqual(platform.calls.last, .cancel(1))
            XCTAssertFalse(platform.calls.contains(.complete(1, .application)))
            XCTAssertEqual(platform.mainDisplay, 7)
        }
    }

    func testConsumedFailedCommitIsRolledBackBeforeReturningFailure() {
        let platform = configuredPlatform()
        platform.failCompleteCalls = [1]
        platform.mutateOnFailedCompleteCalls = [1]

        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: platform),
            equals: .completePromotion
        )

        XCTAssertEqual(platform.mainDisplay, 7)
        XCTAssertEqual(platform.bounds[7]?.origin, .zero)
        XCTAssertEqual(platform.bounds[42]?.origin, CGPoint(x: 1_440, y: 0))
        XCTAssertEqual(platform.bounds[99]?.origin, CGPoint(x: 3_360, y: 0))
        XCTAssertEqual(platform.completeCalls, 2, "failed commit must be followed by rollback")
    }

    func testUnknownPostCommitTopologyRetainsAuthorityWithoutOverwritingIt() {
        let platform = configuredPlatform()
        platform.corruptAfterCompleteCalls = [1]

        let token = assertRestorationRequired(
            PrimaryDisplayController.promote(displayID: 42, using: platform),
            equals: .restorationTopologyChanged
        )

        XCTAssertEqual(platform.completeCalls, 1)
        if let token {
            let calls = platform.calls.count
            assertRestoreFailure(
                PrimaryDisplayController.restore(token, using: platform),
                equals: .restorationTopologyChanged
            )
            XCTAssertEqual(platform.calls.count, calls)
        }
    }

    func testUnstablePostCommitReadbackNeverClaimsActiveOrOverwritesUnknownState() {
        let platform = configuredPlatform()
        // Original snapshot reads 6 frames; mutate after the first post-commit sample's final frame.
        platform.mutateBoundsAfterReadCalls = [9]

        _ = assertRestorationRequired(
            PrimaryDisplayController.promote(displayID: 42, using: platform),
            equals: .restorationTopologyChanged
        )
        XCTAssertEqual(platform.completeCalls, 1)
    }

    func testFailedRollbackReturnsAuthorityForExplicitRetry() throws {
        let platform = configuredPlatform()
        platform.failCompleteCalls = [1, 2]
        platform.mutateOnFailedCompleteCalls = [1]

        let token: PrimaryDisplayController.RestoreToken
        switch PrimaryDisplayController.promote(displayID: 42, using: platform) {
        case .restorationRequired(let retained, let error):
            XCTAssertEqual(error, .completeRestoration)
            token = retained
        case .active, .failed:
            return XCTFail("failed rollback must retain a retry token")
        }

        platform.failCompleteCalls = []
        try restore(token, using: platform)
        XCTAssertEqual(platform.mainDisplay, 7)
        XCTAssertEqual(platform.bounds[99]?.origin, CGPoint(x: 3_360, y: 0))
    }

    func testConsumedRestoreRetriesOnlyFromKnownCommittedTopology() throws {
        let platform = configuredPlatform()
        let token = try activeToken(
            from: PrimaryDisplayController.promote(displayID: 42, using: platform)
        )
        platform.failCompleteCalls = [2]

        let retained: PrimaryDisplayController.RestoreToken
        switch PrimaryDisplayController.restore(token, using: platform) {
        case .retryRequired(let value, let error):
            XCTAssertEqual(error, .completeRestoration)
            retained = value
        case .restored:
            return XCTFail("a failed unchanged restore is not proven restored")
        }

        platform.failCompleteCalls = []
        try restore(retained, using: platform)
        XCTAssertEqual(platform.mainDisplay, 7)
        XCTAssertEqual(platform.bounds[7]?.origin, .zero)
        XCTAssertEqual(platform.bounds[42]?.origin, CGPoint(x: 1_440, y: 0))
        XCTAssertEqual(platform.bounds[99]?.origin, CGPoint(x: 3_360, y: 0))
    }

    func testConsumedUnknownRestoreTopologyNeverExpandsOverwriteAuthority() throws {
        let platform = configuredPlatform()
        let token = try activeToken(
            from: PrimaryDisplayController.promote(displayID: 42, using: platform)
        )
        platform.failCompleteCalls = [2]
        platform.mutateOnFailedCompleteCalls = [2]
        platform.corruptAfterCompleteCalls = [2]

        let retained: PrimaryDisplayController.RestoreToken
        switch PrimaryDisplayController.restore(token, using: platform) {
        case .retryRequired(let value, let error):
            XCTAssertEqual(error, .restorationTopologyChanged)
            retained = value
        case .restored:
            return XCTFail("unknown same-ID topology must not be adopted")
        }
        let calls = platform.calls.count
        assertRestoreFailure(
            PrimaryDisplayController.restore(retained, using: platform),
            equals: .restorationTopologyChanged
        )
        XCTAssertEqual(platform.calls.count, calls, "retry must fail before a new mutation")
    }

    func testRestorationFailureKeepsOwnerTokenUntilSuccessfulRetry() throws {
        let token = try makeToken()
        var restoreCalls = 0
        let owner = PrimaryDisplayTopologyOwner(
            promote: { _ in .active(token) },
            restore: { restored in
                restoreCalls += 1
                XCTAssertEqual(restored.promotedDisplay, 42)
                return restoreCalls == 1
                    ? .retryRequired(restored, .completeRestoration)
                    : .restored
            }
        )
        let lease = owner.makeLease()

        XCTAssertFalse(owner.hasRetainedTopology)
        XCTAssertFalse(owner.requiresRestorationRepair(for: lease))
        XCTAssertEqual(owner.promote(displayID: 42, lease: lease), .active(displayID: 42))
        XCTAssertTrue(owner.hasRetainedTopology)
        XCTAssertFalse(owner.requiresRestorationRepair(for: lease))
        XCTAssertEqual(
            owner.restore(lease: lease),
            .restorationFailed(displayID: 42, error: .completeRestoration)
        )
        XCTAssertTrue(owner.hasRetainedTopology)
        XCTAssertTrue(owner.requiresRestorationRepair(for: lease))
        XCTAssertTrue(owner.hasPendingRestore(for: lease))
        XCTAssertEqual(owner.restore(lease: lease), .inactive)
        XCTAssertFalse(owner.hasRetainedTopology)
        XCTAssertFalse(owner.requiresRestorationRepair(for: lease))
        XCTAssertFalse(owner.hasPendingRestore(for: lease))
        XCTAssertEqual(owner.restore(lease: lease), .inactive)
        XCTAssertEqual(restoreCalls, 2)
    }

    func testProcessOwnerRejectsSecondLeaseAndNeverOverwritesAuthority() throws {
        let token = try makeToken()
        var promotions: [CGDirectDisplayID] = []
        var restorations: [CGDirectDisplayID] = []
        let owner = PrimaryDisplayTopologyOwner(
            promote: { displayID in
                promotions.append(displayID)
                return .active(token)
            },
            restore: {
                restorations.append($0.promotedDisplay)
                return .restored
            }
        )
        let first = owner.makeLease()
        let second = owner.makeLease()

        XCTAssertEqual(owner.promote(displayID: 42, lease: first), .active(displayID: 42))
        XCTAssertEqual(owner.promote(displayID: 99, lease: first), .active(displayID: 42))
        XCTAssertEqual(owner.promote(displayID: 99, lease: second), .busy(activeDisplayID: 42))
        XCTAssertEqual(promotions, [42])
        XCTAssertEqual(owner.restore(lease: second), .inactive)
        XCTAssertTrue(restorations.isEmpty)
        XCTAssertTrue(owner.hasPendingRestore(for: first))
        XCTAssertEqual(owner.restore(lease: first), .inactive)
        XCTAssertEqual(restorations, [42])
    }

    func testOwnerNeverReportsFailedPromotionRollbackAsActiveOnReentry() throws {
        let token = try makeToken()
        var promotions = 0
        let owner = PrimaryDisplayTopologyOwner(
            promote: { _ in
                promotions += 1
                return .restorationRequired(token, .completeRestoration)
            },
            restore: { _ in .restored }
        )
        let lease = owner.makeLease()
        let failed = PrimaryDisplayTopologyState.restorationFailed(
            displayID: 42, error: .completeRestoration
        )

        XCTAssertEqual(owner.promote(displayID: 42, lease: lease), failed)
        XCTAssertEqual(owner.promote(displayID: 42, lease: lease), failed)
        XCTAssertEqual(promotions, 1)
        XCTAssertEqual(owner.restore(lease: lease), .inactive)
    }

    func testOwnerNeverReportsActiveAfterRestoreFailure() throws {
        let token = try makeToken()
        var restoreCalls = 0
        let owner = PrimaryDisplayTopologyOwner(
            promote: { _ in .active(token) },
            restore: { _ in
                restoreCalls += 1
                return restoreCalls == 1
                    ? .retryRequired(token, .restorationPostcondition)
                    : .restored
            }
        )
        let lease = owner.makeLease()

        XCTAssertEqual(owner.promote(displayID: 42, lease: lease), .active(displayID: 42))
        let failed = PrimaryDisplayTopologyState.restorationFailed(
            displayID: 42, error: .restorationPostcondition
        )
        XCTAssertEqual(owner.restore(lease: lease), failed)
        XCTAssertEqual(owner.promote(displayID: 42, lease: lease), failed)
        XCTAssertEqual(owner.restore(lease: lease), .inactive)
    }

    func testRestoreRejectsDisplayIdentityChangeAndPreservesRetryAuthority() throws {
        let platform = configuredPlatform()
        let token = try activeToken(
            from: PrimaryDisplayController.promote(displayID: 42, using: platform)
        )
        platform.online.append(123)

        assertRestoreFailure(
            PrimaryDisplayController.restore(token, using: platform),
            equals: .restorationTopologyChanged
        )
        XCTAssertEqual(platform.completeCalls, 1)
    }

    func testRestoreNeverOverwritesSameIdentityExternalLayoutOrMainChange() throws {
        for mutate in ["bounds", "main"] {
            let platform = configuredPlatform()
            let token = try activeToken(
                from: PrimaryDisplayController.promote(displayID: 42, using: platform)
            )
            let callsBeforeRestore = platform.calls.count
            if mutate == "bounds", var frame = platform.bounds[99] {
                frame.origin.x += 48
                platform.bounds[99] = frame
            } else {
                platform.mainDisplay = 99
            }

            assertRestoreFailure(
                PrimaryDisplayController.restore(token, using: platform),
                equals: .restorationTopologyChanged
            )
            XCTAssertEqual(
                platform.calls.count, callsBeforeRestore,
                "external \(mutate) change must be rejected before begin"
            )
        }
    }

    func testStableDisplayIdentityReplacementIsRejectedBeforeRestoreMutation() throws {
        let platform = configuredPlatform()
        let token = try activeToken(
            from: PrimaryDisplayController.promote(displayID: 42, using: platform)
        )
        let calls = platform.calls.count
        platform.identities[42] = "replacement-display-42"

        assertRestoreFailure(
            PrimaryDisplayController.restore(token, using: platform),
            equals: .restorationTopologyChanged
        )
        XCTAssertEqual(platform.calls.count, calls)
    }

    func testStableIdentityChangeDuringInitialSampleFailsBeforeMutation() {
        let platform = configuredPlatform()
        platform.mutateIdentityAfterReadCalls = [3]

        assertPromotionFailure(
            PrimaryDisplayController.promote(displayID: 42, using: platform),
            equals: .snapshotUnavailable
        )
        XCTAssertTrue(platform.calls.isEmpty)
    }

    private func configuredPlatform() -> FakePrimaryDisplayPlatform {
        let platform = FakePrimaryDisplayPlatform()
        platform.mainDisplay = 7
        platform.active = [7, 42, 99]
        platform.online = [7, 42, 99]
        platform.identities = [7: "display-7", 42: "display-42", 99: "display-99"]
        platform.bounds = [
            7: CGRect(x: 0, y: 0, width: 1_440, height: 900),
            42: CGRect(x: 1_440, y: 0, width: 1_920, height: 1_080),
            99: CGRect(x: 3_360, y: 0, width: 2_560, height: 1_440),
        ]
        return platform
    }

    private func makeToken() throws -> PrimaryDisplayController.RestoreToken {
        try activeToken(
            from: PrimaryDisplayController.promote(
                displayID: 42,
                using: configuredPlatform()
            )
        )
    }

    private func activeToken(
        from outcome: PrimaryDisplayPromotionOutcome
    ) throws -> PrimaryDisplayController.RestoreToken {
        switch outcome {
        case .active(let token): return token
        case .failed(let error): throw error
        case .restorationRequired(_, let error): throw error
        }
    }

    private func restore(
        _ token: PrimaryDisplayController.RestoreToken,
        using platform: FakePrimaryDisplayPlatform
    ) throws {
        switch PrimaryDisplayController.restore(token, using: platform) {
        case .restored: return
        case .retryRequired(_, let error): throw error
        }
    }

    private func assertPromotionFailure(
        _ outcome: PrimaryDisplayPromotionOutcome,
        equals expected: PrimaryDisplayTopologyError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .failed(let error) = outcome else {
            return XCTFail("expected promotion failure", file: file, line: line)
        }
        XCTAssertEqual(error, expected, file: file, line: line)
    }

    @discardableResult
    private func assertRestorationRequired(
        _ outcome: PrimaryDisplayPromotionOutcome,
        equals expected: PrimaryDisplayTopologyError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) -> PrimaryDisplayController.RestoreToken? {
        guard case .restorationRequired(let token, let error) = outcome else {
            XCTFail("expected retained restoration authority", file: file, line: line)
            return nil
        }
        XCTAssertEqual(error, expected, file: file, line: line)
        return token
    }

    private func assertRestoreFailure(
        _ outcome: PrimaryDisplayRestorationOutcome,
        equals expected: PrimaryDisplayTopologyError,
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        guard case .retryRequired(_, let error) = outcome else {
            return XCTFail("expected restoration failure", file: file, line: line)
        }
        XCTAssertEqual(error, expected, file: file, line: line)
    }
}
