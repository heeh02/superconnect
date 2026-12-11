import Foundation
import SuperconnectProducer
import XCTest
@testable import superconnect_app_standard

final class MacOpticalEvidenceSessionLeaseTests: XCTestCase {
    private let peerIdentity = "harmony-peer-qa"
    private let wallNow: UInt64 = 1_800_000_000
    private let monotonicNow: UInt64 = 50_000_000_000

    func testDomainSeparatedPeerHashMatchesConfigGeneratorVector() {
        XCTAssertEqual(
            MacOpticalEvidenceDomainHash.peerIdentity(peerIdentity),
            "ed77b6b7bb82aecd7e0e828f7df9a05c595c3fa0599cd16b61100163244741a1"
        )
    }

    func testAuthenticatedExactPeerAndHostGenerationYieldOneProducerConfiguration() throws {
        let lease = try makeLease()
        try lease.registerSessionOpen(hostConnectionGeneration: 2)
        try lease.authorizeAuthenticatedPeer(
            peerIdentity: peerIdentity,
            hostConnectionGeneration: 2,
            hasAuthenticatedRecords: true
        )
        XCTAssertEqual(lease.snapshot(), .authorized(hostConnectionGeneration: 2))

        let configuration = try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
        XCTAssertEqual(configuration.sessionIDHashHex, String(repeating: "3", count: 64))
        XCTAssertEqual(configuration.generation, 7)
        XCTAssertEqual(lease.snapshot(), .producerClaimed(hostConnectionGeneration: 2))
    }

    func testMissingAuthenticationPeerWrongPeerAndWrongGenerationTerminate() throws {
        let cases: [(String?, Int, Bool, MacOpticalEvidenceSessionError)] = [
            (peerIdentity, 2, false, .authenticatedRecordsRequired),
            (nil, 2, true, .peerIdentityMissing),
            ("wrong-peer", 2, true, .peerIdentityMismatch),
            (peerIdentity, 1, true, .hostGenerationMismatch(expected: 2, actual: 1)),
            (peerIdentity, 3, true, .hostGenerationMismatch(expected: 2, actual: 3)),
        ]
        for (peer, generation, authenticated, expected) in cases {
            let lease = try makeLease()
            if generation == 2 {
                try lease.registerSessionOpen(hostConnectionGeneration: 2)
            }
            if generation == 2 {
                XCTAssertThrowsError(
                    try lease.authorizeAuthenticatedPeer(
                        peerIdentity: peer,
                        hostConnectionGeneration: generation,
                        hasAuthenticatedRecords: authenticated
                    )
                ) { error in
                    XCTAssertEqual(error as? MacOpticalEvidenceSessionError, expected)
                }
            } else {
                XCTAssertThrowsError(
                    try lease.registerSessionOpen(hostConnectionGeneration: generation)
                ) { error in
                    XCTAssertEqual(error as? MacOpticalEvidenceSessionError, expected)
                }
            }
            XCTAssertEqual(lease.snapshot(), .terminated)
            XCTAssertThrowsError(
                try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
            ) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .terminated)
            }
        }
    }

    func testExpiryIsRecheckedAtHandshakeAgainstWallAndMonotonicDeadlines() throws {
        var wall = wallNow
        var monotonic = monotonicNow
        let wallExpired = try makeLease(wall: { wall }, monotonic: { monotonic })
        try wallExpired.registerSessionOpen(hostConnectionGeneration: 2)
        wall = wallNow + 61
        XCTAssertThrowsError(
            try wallExpired.authorizeAuthenticatedPeer(
                peerIdentity: peerIdentity,
                hostConnectionGeneration: 2,
                hasAuthenticatedRecords: true
            )
        ) { error in
            XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .expired)
        }

        wall = wallNow - 10_000 // wall rollback must not extend the one-minute lease
        monotonic = monotonicNow + 61_000_000_000
        let monotonicExpired = try makeLease(
            claimedAt: wallNow,
            initialMonotonic: monotonicNow,
            wall: { wall },
            monotonic: { monotonic }
        )
        // Registration happened at the initial monotonic time; only the handshake observes expiry.
        monotonic = monotonicNow
        try monotonicExpired.registerSessionOpen(hostConnectionGeneration: 2)
        monotonic = monotonicNow + 61_000_000_000
        XCTAssertThrowsError(
            try monotonicExpired.authorizeAuthenticatedPeer(
                peerIdentity: peerIdentity,
                hostConnectionGeneration: 2,
                hasAuthenticatedRecords: true
            )
        ) { error in
            XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .expired)
        }
    }

    func testSecondProducerClaimTerminatesInsteadOfReturningNilOrReusingConfig() throws {
        let lease = try authorizedLease()
        _ = try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
        XCTAssertThrowsError(
            try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
        ) { error in
            XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .producerAlreadyClaimed)
        }
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    func testSecondSessionOpenTerminatesBeforeAnotherHandshake() throws {
        let lease = try makeLease()
        try lease.registerSessionOpen(hostConnectionGeneration: 2)
        XCTAssertThrowsError(try lease.registerSessionOpen(hostConnectionGeneration: 2)) { error in
            XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .sessionOpenAlreadyClaimed)
        }
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    func testRetryReconfigureDowngradeRecoveryAndOpticalFatalAllTerminate() throws {
        for transition in MacOpticalEvidenceDisallowedTransition.allCases {
            let lease = try authorizedLease()
            XCTAssertFalse(lease.terminateForDisallowedTransition(transition))
            XCTAssertEqual(lease.snapshot(), .terminated)
            XCTAssertThrowsError(
                try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
            ) { error in
                XCTAssertEqual(error as? MacOpticalEvidenceSessionError, .terminated)
            }
        }
    }

    func testConcurrentIndependentClaimsHaveExactlyOneWinner() throws {
        let lease = try authorizedLease()
        let queue = DispatchQueue(label: "optical-lease-race", attributes: .concurrent)
        let group = DispatchGroup()
        let lock = NSLock()
        var successes = 0
        var failures: [MacOpticalEvidenceSessionError] = []
        for _ in 0..<2 {
            group.enter()
            queue.async {
                defer { group.leave() }
                do {
                    _ = try lease.takeProducerConfiguration(hostConnectionGeneration: 2)
                    lock.lock(); successes += 1; lock.unlock()
                } catch {
                    lock.lock()
                    failures.append(error as? MacOpticalEvidenceSessionError ?? .terminated)
                    lock.unlock()
                }
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 2), .success)
        XCTAssertEqual(successes, 1)
        XCTAssertEqual(failures, [.producerAlreadyClaimed])
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    private func authorizedLease() throws -> MacOpticalEvidenceSessionLease {
        let lease = try makeLease()
        try lease.registerSessionOpen(hostConnectionGeneration: 2)
        try lease.authorizeAuthenticatedPeer(
            peerIdentity: peerIdentity,
            hostConnectionGeneration: 2,
            hasAuthenticatedRecords: true
        )
        return lease
    }

    private func makeLease(
        claimedAt: UInt64? = nil,
        initialMonotonic: UInt64? = nil,
        wall: (() -> UInt64)? = nil,
        monotonic: (() -> UInt64)? = nil
    ) throws -> MacOpticalEvidenceSessionLease {
        let contract = MacOpticalEvidenceLaunchContract(
            sourceSHA: String(repeating: "1", count: 40),
            bundleIdentifier: "com.superconnect.standard",
            executableSHA256: String(repeating: "2", count: 64),
            sessionIDHashHex: String(repeating: "3", count: 64),
            receiverGeneration: 7,
            expectedPeerIdentityHashHex: MacOpticalEvidenceDomainHash.peerIdentity(peerIdentity),
            expectedHostConnectionGeneration: 2,
            expiresAtUnixSeconds: wallNow + 60
        )
        let grant = try MacOpticalEvidenceLaunchGrant(
            contract: contract,
            bindingHashHex: String(repeating: "5", count: 64),
            claimedAtUnixSeconds: claimedAt ?? wallNow
        )
        return MacOpticalEvidenceSessionLease(
            grant: grant,
            initialMonotonicNs: initialMonotonic ?? monotonicNow,
            nowUnixSeconds: wall ?? { self.wallNow },
            nowMonotonicNs: monotonic ?? { self.monotonicNow }
        )
    }
}
