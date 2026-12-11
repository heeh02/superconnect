import Foundation
import SuperconnectCore

enum HostMediaLedgerAllocation: Equatable {
    case pending(PortableMediaTicket)
    case dropped(PortableMediaDropReason)
    case compatibilityBypass
    case rejected
}

enum HostMediaLedgerSettlement: Equatable {
    case recorded
    case alreadySettled
    case compatibilityBypass
    case rejected
}

/// Serializes the platform's facts into the universal Rust media ledger. It owns no encoded bytes,
/// producer, transport, callback or Network.framework object.
final class HostMediaLedgerDriver: @unchecked Sendable {
    private let lock = NSLock()
    private var runtime: PortableMediaLedgerRuntime?
    private var generation: UInt64
    private var failed = false

    init(maxPending: UInt32 = 256, initialGeneration: UInt64 = 1, firstToken: UInt64 = 1) {
        generation = initialGeneration
        do {
            runtime = try PortableMediaLedgerRuntime(
                maxPending: maxPending,
                generation: initialGeneration,
                firstToken: firstToken
            )
        } catch {
            runtime = nil
            failed = PortableMediaLedgerRuntime.usesPortableCore
        }
    }

    func record(
        sourceFrameID: UInt64,
        encodedBytes: Int,
        encodedAt: UInt64
    ) -> HostMediaLedgerAllocation {
        lock.lock(); defer { lock.unlock() }
        guard !failed else { return .rejected }
        guard let runtime else { return .compatibilityBypass }
        do {
            switch try runtime.recordEncoded(
                generation: generation,
                sourceFrameID: sourceFrameID,
                encodedBytes: UInt64(encodedBytes),
                encodedAt: encodedAt
            ) {
            case .pending(let ticket) where encodedBytes == 0:
                guard case .recorded = try runtime.recordTerminal(
                    .dropped(.invalidAccessUnit), ticket: ticket
                ) else {
                    failed = true
                    return .rejected
                }
                return .dropped(.invalidAccessUnit)
            case .pending(let ticket):
                return .pending(ticket)
            case .dropped(_, let reason):
                return .dropped(reason)
            case .rejected(.inactiveGeneration), .rejected(.staleGeneration):
                // A producer callback can arrive after disconnect/reconfigure has already drained
                // its generation. Reject that AU, but keep the ledger usable for the next session.
                return .rejected
            case .rejected:
                failed = true
                return .rejected
            }
        } catch {
            failed = true
            return .rejected
        }
    }

    func settle(
        _ ticket: PortableMediaTicket,
        as terminal: PortableMediaTerminal
    ) -> HostMediaLedgerSettlement {
        lock.lock(); defer { lock.unlock() }
        guard !failed else { return .rejected }
        guard let runtime else { return .compatibilityBypass }
        do {
            switch try runtime.recordTerminal(terminal, ticket: ticket) {
            case .recorded:
                return .recorded
            case .rejected(.staleGeneration), .rejected(.duplicateTerminal):
                return .alreadySettled
            case .rejected:
                failed = true
                return .rejected
            }
        } catch {
            failed = true
            return .rejected
        }
    }

    func settleReliable(
        _ ticket: PortableMediaTicket,
        completion: HostReliableVideoGate.Completion
    ) -> HostMediaLedgerSettlement {
        let terminal: PortableMediaTerminal
        switch completion {
        case .current(.submitted): terminal = .reliableSubmitted
        case .current(.failed): terminal = .dropped(.routeUnavailable)
        case .current(.cancelled): terminal = .dropped(.disconnected)
        case .stale: terminal = .dropped(.staleProducer)
        }
        return settle(ticket, as: terminal)
    }

    @discardableResult
    func advance(_ cause: PortableMediaGenerationChange) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !failed else { return false }
        guard let runtime else { return true }
        guard generation < UInt64.max else {
            failed = true
            return false
        }
        let next = generation + 1
        do {
            switch try runtime.changeGeneration(to: next, cause: cause) {
            case .advanced:
                generation = next
                return true
            case .rejected:
                failed = true
                return false
            }
        } catch {
            failed = true
            return false
        }
    }

    func snapshot() -> PortableMediaLedgerSnapshot? {
        lock.lock(); defer { lock.unlock() }
        guard !failed, let runtime else { return nil }
        return try? runtime.snapshot()
    }

    func droppedCount(for reason: PortableMediaDropReason) -> UInt64? {
        lock.lock(); defer { lock.unlock() }
        guard !failed, let runtime else { return nil }
        return try? runtime.droppedCount(for: reason)
    }
}
