import Foundation
import SuperconnectCore

protocol MacReceiverTransportAdmissionControlling: AnyObject {
    func authenticationCompleted(
        for owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    )
    func release(
        owner: MacReceiverTransportOwnerID,
        completion: ((MacReceiverTransportCommandResult) -> Void)?
    )
}

extension MacReceiverTransportRuntime: MacReceiverTransportAdmissionControlling {}

/// Exact owner/generation bridge between the semantic Session admission effect and the transport's
/// Rust admission reducer. Socket readiness never reaches this bridge. A claim is produced only
/// after `MacReceiverTransportRuntime.authenticationCompleted` reports that the pending owner was
/// atomically promoted; release is accepted once for that same owner-scoped claim.
public final class MacPrivateResponderAdmissionDriver: MacPrivateResponderAdmissionDriving {
    private enum ClaimCompletion {
        case accepted(PortableSessionAdmissionClaimID)
        case rejected
        case stale
    }

    private enum State: Equatable {
        case idle
        case claiming(MacPrivateResponderOperationContext)
        case claimed(MacPrivateResponderOperationContext, PortableSessionAdmissionClaimID)
        case failed
        case releasing(PortableSessionAdmissionClaimID)
        case released
    }

    private let generation: PortableSessionGeneration
    private let owner: MacReceiverTransportOwnerID
    private weak var transport: (any MacReceiverTransportAdmissionControlling)?
    private let lock = NSLock()
    private var state: State = .idle

    public convenience init(
        generation: PortableSessionGeneration,
        owner: MacReceiverTransportOwnerID,
        transport: MacReceiverTransportRuntime
    ) {
        self.init(generation: generation, owner: owner, controller: transport)
    }

    init(
        generation: PortableSessionGeneration,
        owner: MacReceiverTransportOwnerID,
        transport: any MacReceiverTransportAdmissionControlling
    ) {
        self.generation = generation
        self.owner = owner
        self.transport = transport
    }

    private init(
        generation: PortableSessionGeneration,
        owner: MacReceiverTransportOwnerID,
        controller: any MacReceiverTransportAdmissionControlling
    ) {
        self.generation = generation
        self.owner = owner
        self.transport = controller
    }

    public func claim(
        context: MacPrivateResponderOperationContext,
        peer: String,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>
        ) -> Void
    ) {
        guard context.generation == generation,
              (try? PortableSessionIdentity(peer)) != nil else {
            completeFailure(context, code: "invalid_admission_claim", completion: completion)
            return
        }

        let controller: (any MacReceiverTransportAdmissionControlling)? = lock.withLock {
            guard state == .idle, let transport else { return nil }
            state = .claiming(context)
            return transport
        }
        guard let controller else {
            completeFailure(context, code: "admission_claim_unavailable", completion: completion)
            return
        }

        controller.authenticationCompleted(for: owner) { [weak self] result in
            self?.finishClaim(context: context, result: result, completion: completion)
        }
    }

    public func release(
        generation releaseGeneration: PortableSessionGeneration,
        claim: PortableSessionAdmissionClaimID
    ) {
        guard releaseGeneration == generation else { return }
        let controller: (any MacReceiverTransportAdmissionControlling)? = lock.withLock {
            guard case .claimed(_, let activeClaim) = state,
                  activeClaim == claim, let transport else { return nil }
            state = .releasing(claim)
            return transport
        }
        guard let controller else { return }
        controller.release(owner: owner) { [weak self] _ in
            self?.lock.withLock {
                guard self?.state == .releasing(claim) else { return }
                self?.state = .released
            }
        }
    }

    private func finishClaim(
        context: MacPrivateResponderOperationContext,
        result: MacReceiverTransportCommandResult,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>
        ) -> Void
    ) {
        let outcome: ClaimCompletion = lock.withLock {
            guard state == .claiming(context) else { return .stale }
            if result == .applied {
                let claim = PortableSessionAdmissionClaimID(rawValue: owner.rawValue)!
                state = .claimed(context, claim)
                return .accepted(claim)
            }
            state = .failed
            return .rejected
        }
        switch outcome {
        case .accepted(let claim):
            completion(.init(context: context, result: .success(claim)))
        case .rejected:
            completeFailure(context, code: "admission_claim_rejected", completion: completion)
        case .stale:
            break
        }
    }

    private func completeFailure(
        _ context: MacPrivateResponderOperationContext,
        code: String,
        completion: (
            MacPrivateResponderOperationCompletion<PortableSessionAdmissionClaimID>
        ) -> Void
    ) {
        completion(.init(
            context: context,
            result: .failure(MacPrivateResponderPlatformError(code))
        ))
    }
}

private extension NSLock {
    func withLock<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
