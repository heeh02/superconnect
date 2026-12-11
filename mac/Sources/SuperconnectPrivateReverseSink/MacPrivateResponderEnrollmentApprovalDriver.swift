import Foundation
import SuperconnectCore

/// Value-only enrollment prompt input. The public key is not retained by the driver after the
/// injected approval handler returns; presentation and policy remain outside this platform seam.
public struct MacPrivateResponderEnrollmentApprovalRequest: Equatable, Sendable {
    public let ownerContext: MacPrivateSessionControlWireContext
    public let operationContext: MacPrivateResponderOperationContext
    public let peer: PortableSessionIdentity
    public let peerEnrollmentPublicKey: Data

    public init(
        ownerContext: MacPrivateSessionControlWireContext,
        operationContext: MacPrivateResponderOperationContext,
        peer: PortableSessionIdentity,
        peerEnrollmentPublicKey: Data
    ) {
        self.ownerContext = ownerContext
        self.operationContext = operationContext
        self.peer = peer
        self.peerEnrollmentPublicKey = peerEnrollmentPublicKey
    }
}

/// Owner-scoped adapter from the responder Session approval effect to an injected presenter.
///
/// This type owns no UI, credential, socket or Session transition. Each accepted operation gets a
/// private ticket so duplicate or late presenter callbacks cannot approve a cancelled/reused ID.
public final class MacPrivateResponderEnrollmentApprovalDriver:
    MacPrivateResponderEnrollmentApproving {
    public typealias Approval = (
        MacPrivateResponderEnrollmentApprovalRequest,
        @escaping (Result<Bool, MacPrivateResponderPlatformError>) -> Void
    ) -> Void

    private struct PendingApproval {
        let ticket: UInt64
        let completion: (MacPrivateResponderOperationCompletion<Bool>) -> Void
    }

    private enum Registration {
        case accepted(
            request: MacPrivateResponderEnrollmentApprovalRequest,
            ticket: UInt64
        )
        case rejected(String)
    }

    private let ownerContext: MacPrivateSessionControlWireContext
    private let executor: DispatchQueue
    private let executorKey = DispatchSpecificKey<UInt8>()
    private let approval: Approval
    private var pending = [MacPrivateResponderOperationContext: PendingApproval]()
    private var nextTicket: UInt64 = 1
    private var closed = false

    public init(
        context: MacPrivateSessionControlWireContext,
        executor: DispatchQueue,
        approval: @escaping Approval
    ) {
        ownerContext = context
        self.executor = executor
        self.approval = approval
        executor.setSpecific(key: executorKey, value: 1)
    }

    deinit {
        onExecutor {
            closed = true
            pending.removeAll()
        }
    }

    public func requestApproval(
        context: MacPrivateResponderOperationContext,
        peer: String,
        peerEnrollmentPublicKey: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) {
        let registration = onExecutor {
            registerOwned(
                context: context,
                peer: peer,
                peerEnrollmentPublicKey: peerEnrollmentPublicKey,
                completion: completion
            )
        }
        switch registration {
        case .accepted(let request, let ticket):
            executor.async { [weak self] in
                self?.invokeOwned(request: request, ticket: ticket)
            }
        case .rejected(let code):
            executor.async {
                completion(.init(
                    context: context,
                    result: .failure(MacPrivateResponderPlatformError(code))
                ))
            }
        }
    }

    /// Removes only the exact Session generation and operation. A presenter callback already in
    /// flight is fenced by its ticket and becomes a no-op.
    public func cancel(context: MacPrivateResponderOperationContext) {
        onExecutor {
            guard context.generation == ownerContext.sessionGeneration else { return }
            pending.removeValue(forKey: context)
        }
    }

    public func cancelAll() {
        onExecutor { pending.removeAll() }
    }

    func waitUntilIdleForTesting() {
        onExecutor {}
    }

    private func registerOwned(
        context: MacPrivateResponderOperationContext,
        peer: String,
        peerEnrollmentPublicKey: Data,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) -> Registration {
        dispatchPrecondition(condition: .onQueue(executor))
        guard !closed, context.generation == ownerContext.sessionGeneration else {
            return .rejected("enrollment_approval_stale_generation")
        }
        guard let identity = try? PortableSessionIdentity(peer),
              !peerEnrollmentPublicKey.isEmpty else {
            return .rejected("enrollment_approval_invalid_request")
        }
        guard pending[context] == nil, pending.isEmpty else {
            return .rejected("enrollment_approval_busy")
        }
        guard nextTicket != UInt64.max else {
            return .rejected("enrollment_approval_ticket_exhausted")
        }
        let ticket = nextTicket
        nextTicket += 1
        pending[context] = PendingApproval(ticket: ticket, completion: completion)
        return .accepted(
            request: .init(
                ownerContext: ownerContext,
                operationContext: context,
                peer: identity,
                peerEnrollmentPublicKey: peerEnrollmentPublicKey
            ),
            ticket: ticket
        )
    }

    private func invokeOwned(
        request: MacPrivateResponderEnrollmentApprovalRequest,
        ticket: UInt64
    ) {
        dispatchPrecondition(condition: .onQueue(executor))
        guard !closed,
              pending[request.operationContext]?.ticket == ticket else { return }
        approval(request) { [weak self] result in
            self?.executor.async { [weak self] in
                self?.finishOwned(
                    context: request.operationContext,
                    ticket: ticket,
                    result: result
                )
            }
        }
    }

    private func finishOwned(
        context: MacPrivateResponderOperationContext,
        ticket: UInt64,
        result: Result<Bool, MacPrivateResponderPlatformError>
    ) {
        dispatchPrecondition(condition: .onQueue(executor))
        guard !closed, let current = pending[context], current.ticket == ticket else { return }
        pending.removeValue(forKey: context)
        current.completion(.init(context: context, result: result))
    }

    private func onExecutor<T>(_ body: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: executorKey) == 1 { return try body() }
        return try executor.sync(execute: body)
    }
}
