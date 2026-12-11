import Foundation

public enum IPadCommercialActivationState: Equatable, Sendable {
    case locked
    case requestingEmailCode
    case awaitingEmailCode(
        requestID: String, expiresAtUnixSeconds: UInt64, resendAfterUnixSeconds: UInt64
    )
    case accountAuthenticated(expiresAtUnixSeconds: UInt64)
    case verifyingPaymentOrRestore
    case enrollingDevice
    case refreshingGrant
    case authorized
}

enum IPadCommercialLockedViewLifecycle {
    static func handleRemoval(
        castingAuthorized: Bool,
        wipeCode: () -> Void,
        cancelActivation: () -> Void
    ) {
        wipeCode()
        guard !castingAuthorized else { return }
        cancelActivation()
    }
}

@MainActor
final class IPadEmailActivationOwner {
    typealias Now = @MainActor () -> UInt64
    typealias AccountTokenFactory = @MainActor () -> UUID

    private struct Operation: Equatable {
        let generation: UInt64
        let operation: UInt64
    }

    private let transport: any IPadEmailActivationTransporting
    private let now: Now
    private let accountToken: AccountTokenFactory
    private let codeOwner = IPadEmailCodeOwner()
    private(set) var accountSession: IPadEmailAccountSession?
    private(set) var verifiedGrant: IPadCommercialVerifiedGrant?
    private var requestID: String?
    private var task: Task<Void, Never>?
    private(set) var generation: UInt64 = 0
    private(set) var operation: UInt64 = 0
    private(set) var state: IPadCommercialActivationState = .locked
    var onState: ((IPadCommercialActivationState) -> Void)?
    var onAccountAuthenticated: ((IPadEmailAccountSession) -> Void)?

    init(
        transport: any IPadEmailActivationTransporting,
        now: @escaping Now = { UInt64(Date().timeIntervalSince1970.rounded(.down)) },
        accountToken: @escaping AccountTokenFactory = { UUID() }
    ) {
        self.transport = transport
        self.now = now
        self.accountToken = accountToken
    }

    var castingAuthorized: Bool { state == .authorized && verifiedGrant != nil }
    var codeOwnerHasValue: Bool { codeOwner.hasValue }

    func requestCode(email: String) {
        let operation = beginOperation()
        accountSession?.clear()
        accountSession = nil
        verifiedGrant = nil
        requestID = nil
        guard IPadEmailActivationWire.validEmailInput(email) else {
            setState(.locked)
            return
        }
        setState(.requestingEmailCode)
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                let response = try await self.transport.requestEmailCode(email: email)
                try Task.checkCancellation()
                guard self.isCurrent(operation) else { return }
                let currentSeconds = self.now()
                guard response.expiresAtUnixSeconds > currentSeconds,
                      response.expiresAtUnixSeconds - currentSeconds <= 600,
                      response.resendAfterUnixSeconds >= currentSeconds,
                      response.expiresAtUnixSeconds > response.resendAfterUnixSeconds else {
                    self.finishCurrentOperationLocked()
                    return
                }
                self.requestID = response.requestID
                self.codeOwner.clear()
                self.setState(.awaitingEmailCode(
                    requestID: response.requestID,
                    expiresAtUnixSeconds: response.expiresAtUnixSeconds,
                    resendAfterUnixSeconds: response.resendAfterUnixSeconds
                ))
                self.task = nil
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrent(operation) else { return }
                self.finishCurrentOperationLocked()
            }
        }
    }

    func verifyCode(_ code: String) {
        guard case .awaitingEmailCode(let requestID, _, _) = state else {
            codeOwner.clear()
            return
        }
        do {
            try codeOwner.replace(code)
        } catch {
            return
        }
        task?.cancel()
        task = nil
        generation = next(generation)
        operation = next(operation)
        let current = Operation(generation: generation, operation: operation)
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.codeOwner.clear() }
            do {
                var response = try await self.transport.verifyEmailCode(
                    requestID: requestID, code: self.codeOwner
                )
                defer { response.sessionToken.resetBytes(in: 0..<response.sessionToken.count) }
                try Task.checkCancellation()
                guard self.isCurrent(current) else { return }
                let session = try IPadEmailAccountSession(
                    response: response,
                    appAccountToken: self.accountToken(),
                    now: self.now()
                )
                self.accountSession?.clear()
                self.accountSession = session
                self.requestID = nil
                self.setState(.accountAuthenticated(
                    expiresAtUnixSeconds: response.expiresAtUnixSeconds
                ))
                self.onAccountAuthenticated?(session)
                self.task = nil
            } catch is CancellationError {
                return
            } catch {
                guard self.isCurrent(current) else { return }
                self.finishCurrentOperationLocked()
            }
        }
    }

    func beginPaymentOrRestore() -> Bool {
        guard accountSession != nil, state.isAccountAuthenticated else { return false }
        setState(.verifyingPaymentOrRestore)
        return true
    }

    func beginEnrollingDevice() -> Bool {
        guard accountSession != nil,
              state == .verifyingPaymentOrRestore || state.isAccountAuthenticated else {
            return false
        }
        setState(.enrollingDevice)
        return true
    }

    func beginRefreshingGrant() -> Bool {
        guard accountSession != nil, state == .enrollingDevice else { return false }
        setState(.refreshingGrant)
        return true
    }

    func returnToAccountAuthenticatedAfterStoreFailure() {
        guard let accountSession else {
            setState(.locked)
            return
        }
        guard state == .verifyingPaymentOrRestore else { return }
        setState(.accountAuthenticated(
            expiresAtUnixSeconds: accountSession.expiresAtUnixSeconds
        ))
    }

    /// The argument is produced only after the existing device-proof exchange and the
    /// commercial Rust verifier have accepted a device-bound SC-LICENSE-v1 token.
    func acceptVerifiedGrant(_ value: IPadCommercialVerifiedGrant) -> Bool {
        guard accountSession != nil, state == .refreshingGrant else { return false }
        verifiedGrant = value
        setState(.authorized)
        return true
    }

    func invalidateGrant() {
        invalidateOperation()
        accountSession?.clear()
        accountSession = nil
        verifiedGrant = nil
        requestID = nil
        setState(.locked)
    }

    func cancel() {
        invalidateGrant()
    }

    private func beginOperation() -> Operation {
        task?.cancel()
        task = nil
        codeOwner.clear()
        generation = next(generation)
        operation = next(operation)
        return Operation(generation: generation, operation: operation)
    }

    private func invalidateOperation() {
        task?.cancel()
        task = nil
        codeOwner.clear()
        generation = next(generation)
        operation = next(operation)
    }

    private func isCurrent(_ value: Operation) -> Bool {
        generation == value.generation && operation == value.operation
    }

    private func finishCurrentOperationLocked() {
        codeOwner.clear()
        requestID = nil
        task = nil
        accountSession?.clear()
        accountSession = nil
        verifiedGrant = nil
        setState(.locked)
    }

    private func setState(_ value: IPadCommercialActivationState) {
        state = value
        onState?(value)
    }

    private func next(_ value: UInt64) -> UInt64 { value == UInt64.max ? 1 : value + 1 }
}

extension IPadCommercialActivationState {
    var isAccountAuthenticated: Bool {
        if case .accountAuthenticated = self { return true }
        return false
    }
}
