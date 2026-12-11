import Foundation
import SuperconnectProducer

enum MacOpticalEvidenceSessionError: Error, Equatable, CustomStringConvertible {
    case authenticatedRecordsRequired
    case peerIdentityMissing
    case peerIdentityMismatch
    case hostGenerationMismatch(expected: Int, actual: Int)
    case expired
    case sessionOpenAlreadyClaimed
    case alreadyAuthorized
    case notAuthorized
    case producerAlreadyClaimed
    case terminated

    var description: String {
        switch self {
        case .authenticatedRecordsRequired: return "authenticated record layer is not active"
        case .peerIdentityMissing: return "authenticated peer identity is missing"
        case .peerIdentityMismatch: return "authenticated peer identity hash mismatch"
        case .hostGenerationMismatch(let expected, let actual):
            return "HostConnection generation mismatch (expected \(expected), got \(actual))"
        case .expired: return "optical evidence session expired before handshake"
        case .sessionOpenAlreadyClaimed: return "optical evidence Session open was already claimed"
        case .alreadyAuthorized: return "optical evidence handshake authorization was repeated"
        case .notAuthorized: return "optical evidence Producer requested before handshake authorization"
        case .producerAlreadyClaimed: return "optical evidence Producer identity was already claimed"
        case .terminated: return "optical evidence session is terminal"
        }
    }
}

enum MacOpticalEvidenceDisallowedTransition: String, CaseIterable {
    case retry
    case reconfigure
    case udpDowngrade
    case recovery
    case projectionRestart
    case wakeReconnect
    case opticalFatal
    case secondProducer
    case manualDisconnect
}

enum MacOpticalEvidenceSessionState: Equatable {
    case awaitingHandshake
    case sessionOpening(hostConnectionGeneration: Int)
    case authorized(hostConnectionGeneration: Int)
    case producerClaimed(hostConnectionGeneration: Int)
    case terminated
}

/// Process-wide one-shot broker shared by every HostConnection built by AppEnvironment. It retains
/// no raw peer identity and yields the typed Producer configuration exactly once, after auth.
final class MacOpticalEvidenceSessionLease: @unchecked Sendable {
    private let lock = NSLock()
    private let grant: MacOpticalEvidenceLaunchGrant
    private let deadlineMonotonicNs: UInt64
    private let nowUnixSeconds: () -> UInt64
    private let nowMonotonicNs: () -> UInt64
    private var state = MacOpticalEvidenceSessionState.awaitingHandshake

    init(
        grant: MacOpticalEvidenceLaunchGrant,
        initialMonotonicNs: UInt64 = DispatchTime.now().uptimeNanoseconds,
        nowUnixSeconds: @escaping () -> UInt64 = {
            UInt64(max(0, Date().timeIntervalSince1970.rounded(.down)))
        },
        nowMonotonicNs: @escaping () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    ) {
        self.grant = grant
        self.nowUnixSeconds = nowUnixSeconds
        self.nowMonotonicNs = nowMonotonicNs
        let remaining = grant.contract.expiresAtUnixSeconds &- grant.claimedAtUnixSeconds
        let duration: UInt64
        if remaining > UInt64.max / 1_000_000_000 {
            duration = UInt64.max
        } else {
            duration = remaining * 1_000_000_000
        }
        let (deadline, overflow) = initialMonotonicNs.addingReportingOverflow(duration)
        deadlineMonotonicNs = overflow ? UInt64.max : deadline
    }

    var isEvidenceMode: Bool { true }
    var bindingHashForDiagnostics: String { grant.bindingHashHex }

    func remainingMonotonicNanoseconds() -> UInt64 {
        locked {
            let now = nowMonotonicNs()
            return now >= deadlineMonotonicNs ? 0 : deadlineMonotonicNs - now
        }
    }

    func expireIfNeeded() -> Bool {
        locked {
            guard state != .terminated, isExpired else { return false }
            state = .terminated
            return true
        }
    }

    func snapshot() -> MacOpticalEvidenceSessionState {
        locked { state }
    }

    func registerSessionOpen(hostConnectionGeneration: Int) throws {
        try locked {
            guard case .awaitingHandshake = state else {
                let error: MacOpticalEvidenceSessionError = state == .terminated
                    ? .terminated : .sessionOpenAlreadyClaimed
                state = .terminated
                throw error
            }
            guard !isExpired else { return try terminateVoid(.expired) }
            let expected = grant.contract.expectedHostConnectionGeneration
            guard hostConnectionGeneration == expected else {
                return try terminateVoid(.hostGenerationMismatch(
                    expected: expected,
                    actual: hostConnectionGeneration
                ))
            }
            state = .sessionOpening(hostConnectionGeneration: hostConnectionGeneration)
        }
    }

    func authorizeAuthenticatedPeer(
        peerIdentity: String?,
        hostConnectionGeneration: Int,
        hasAuthenticatedRecords: Bool
    ) throws {
        try locked {
            guard case .sessionOpening(let openedGeneration) = state else {
                let error: MacOpticalEvidenceSessionError = state == .terminated
                    ? .terminated : .alreadyAuthorized
                state = .terminated
                throw error
            }
            guard !isExpired else { return try terminateVoid(.expired) }
            guard hasAuthenticatedRecords else {
                return try terminateVoid(.authenticatedRecordsRequired)
            }
            guard let peerIdentity, !peerIdentity.isEmpty else {
                return try terminateVoid(.peerIdentityMissing)
            }
            let expectedGeneration = grant.contract.expectedHostConnectionGeneration
            guard hostConnectionGeneration == expectedGeneration,
                  hostConnectionGeneration == openedGeneration else {
                return try terminateVoid(.hostGenerationMismatch(
                    expected: expectedGeneration,
                    actual: hostConnectionGeneration
                ))
            }
            guard MacOpticalEvidenceDomainHash.peerIdentity(peerIdentity)
                    == grant.contract.expectedPeerIdentityHashHex else {
                return try terminateVoid(.peerIdentityMismatch)
            }
            state = .authorized(hostConnectionGeneration: hostConnectionGeneration)
        }
    }

    func takeProducerConfiguration(
        hostConnectionGeneration: Int
    ) throws -> OpticalWatermarkSessionConfiguration {
        try locked {
            switch state {
            case .awaitingHandshake, .sessionOpening:
                return try terminate(.notAuthorized)
            case .authorized(let authorizedGeneration):
                guard hostConnectionGeneration == authorizedGeneration else {
                    return try terminate(.hostGenerationMismatch(
                        expected: authorizedGeneration,
                        actual: hostConnectionGeneration
                    ))
                }
                guard !isExpired else { return try terminate(.expired) }
                do {
                    let configuration = try OpticalWatermarkSessionConfiguration(
                        sessionIDHashHex: grant.contract.sessionIDHashHex,
                        generation: grant.contract.receiverGeneration
                    )
                    state = .producerClaimed(hostConnectionGeneration: hostConnectionGeneration)
                    return configuration
                } catch {
                    state = .terminated
                    throw error
                }
            case .producerClaimed:
                return try terminate(.producerAlreadyClaimed)
            case .terminated:
                throw MacOpticalEvidenceSessionError.terminated
            }
        }
    }

    /// Always returns false so callers can write `guard lease.terminate... else { terminal(); return }`
    /// without accidentally continuing a rebuild path.
    @discardableResult
    func terminateForDisallowedTransition(_ transition: MacOpticalEvidenceDisallowedTransition) -> Bool {
        _ = transition
        locked { state = .terminated }
        return false
    }

    private var isExpired: Bool {
        nowUnixSeconds() >= grant.contract.expiresAtUnixSeconds
            || nowMonotonicNs() >= deadlineMonotonicNs
    }

    private func terminate<T>(_ error: MacOpticalEvidenceSessionError) throws -> T {
        state = .terminated
        throw error
    }

    private func terminateVoid(_ error: MacOpticalEvidenceSessionError) throws {
        state = .terminated
        throw error
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
