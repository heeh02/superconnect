import AppKit
import Combine
import Foundation
import SuperconnectBaselineEntitlement
import SuperconnectMacCommercial

public enum CommercialAccessFailure: Equatable, Sendable {
    case unconfigured
    case invalidInput
    case accountAuthentication
    case paymentVerification
    case deviceEnrollment
    case grantRefresh
    case unavailable
}

public enum CommercialAccessState: Equatable, Sendable {
    case locked
    case requestingEmailCode
    case awaitingEmailCode(requestID: String)
    case accountAuthenticated
    case verifying
    case enrolling
    case refreshing
    case authorized(CommercialRuntimeGrant)
    case deletingAccount
    case failed(CommercialAccessFailure)
}

/// Owns the activation workflow at the Mac composition boundary. Email-code success only installs
/// an account session; payment verification, device enrollment and signed-grant refresh remain
/// separate authoritative steps before the view model can publish `.authorized`. Email and code
/// bodies are encoded synchronously before a task starts, then the UI strings and input buffers are
/// cleared; async work captures only a bounded encoded-body owner and operation identity.
@MainActor
public final class CommercialAccessViewModel: ObservableObject {
    @Published public private(set) var state: CommercialAccessState = .locked
    @Published public var email = ""
    @Published public var code = ""
    @Published public private(set) var accountDeletionFailed = false

    private let service: (any MacCommercialActivationServicing)?
    private let runtimeAccess: (any MacCommercialRuntimeAccessing)?
    private let checkoutOpener: @MainActor (URL) -> Bool
    private var requestID: String?
    private var pendingCheckoutCallback: MacCommercialCheckoutCallback?
    /// Process-local, one-shot admission. It starts disarmed, deletion always disarms it, and only
    /// an explicit checkout open in an authenticated session may arm it. It never mutates the
    /// durable grant-deletion fence owned by `MacCommercialAccessRuntime`.
    private var checkoutCallbackArmed = false
    private var operation: UInt64 = 0
    private var generation: UInt64 = 0
    private var task: Task<Void, Never>?
    private var pendingBodyOwner: MacCommercialSensitiveDataOwner?
    private let emailBuffer = MacCommercialSensitiveTextBuffer()
    private let codeBuffer = MacCommercialSensitiveTextBuffer()

    public init(
        service: (any MacCommercialActivationServicing)? = nil,
        runtimeAccess: (any MacCommercialRuntimeAccessing)? = nil,
        checkoutOpener: @escaping @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    ) {
        self.service = service
        self.runtimeAccess = runtimeAccess
        self.checkoutOpener = checkoutOpener
    }

    public var checkoutURL: URL? { service?.checkoutURL }
    public var isConfigured: Bool { service != nil }
    public var isRuntimeMode: Bool { service == nil && runtimeAccess != nil }
    public var canRequestRuntimeIntent: Bool {
        isRuntimeMode && runtimeAccess?.canRequestRuntimeIntent == true
    }
    public var isAuthorized: Bool {
        if case .authorized = state { return true }
        return false
    }
    public var emailBufferIsEmpty: Bool { emailBuffer.isEmpty }
    public var codeBufferIsEmpty: Bool { codeBuffer.isEmpty }
    public var requestBodyOwnerIsEmpty: Bool { pendingBodyOwner?.isEmpty ?? true }

    public var canRequestEmailCode: Bool {
        guard service != nil else { return false }
        switch state {
        case .locked, .failed:
            return Self.validEmail(email)
        default:
            return false
        }
    }

    public var canVerifyEmailCode: Bool {
        guard case .awaitingEmailCode = state else { return false }
        return requestID != nil && Self.validCode(code)
    }

    public var canOpenCheckout: Bool {
        service != nil && checkoutURL != nil && state == .accountAuthenticated
    }

    public var canRestorePurchasedAccess: Bool {
        service != nil && state == .accountAuthenticated
    }

    public var canDeleteAccount: Bool {
        guard service != nil else { return false }
        switch state {
        case .accountAuthenticated, .authorized: return true
        default: return false
        }
    }

    public var isDeletingAccount: Bool { state == .deletingAccount }

    public var hasPendingCheckoutCallback: Bool {
        pendingCheckoutCallback != nil
    }
    public var checkoutCallbackAcceptanceArmed: Bool { checkoutCallbackArmed }

    public func shutdown() {
        cancelTaskOnly()
        operation &+= 1
        generation &+= 1
        requestID = nil
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        service?.clearAccountSession()
        clearInputs()
        state = .locked
    }

    /// Projects an SDK-verified grant into the same UI authorization state without routing the
    /// provider-neutral runtime through the legacy email/enroll/refresh state machine.
    public func acceptRuntimeGrant(_ verifiedGrant: VerifiedCommercialGrant) {
        guard service == nil else { return }
        cancelTaskOnly()
        requestID = nil
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        clearInputs()
        state = .authorized(verifiedGrant.grant)
    }

    /// Runtime failures are fail-closed. The legacy service, when present, owns its own state
    /// transitions and is not overwritten by a runtime client.
    public func lockFromRuntime() {
        guard service == nil else { return }
        cancelTaskOnly()
        requestID = nil
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        clearInputs()
        state = .locked
    }

    public func ensureRuntimeAccess() {
        guard isRuntimeMode else { return }
        runtimeAccess?.requestRuntimeIntent(.ensureAccess)
    }

    public func restoreRuntimeAccess() {
        guard isRuntimeMode else { return }
        runtimeAccess?.requestRuntimeIntent(.restoreAccess)
    }

    public func manageRuntimeAccount() {
        guard isRuntimeMode else { return }
        runtimeAccess?.requestRuntimeIntent(.manageAccount)
    }

    public func signOutRuntime() {
        guard isRuntimeMode else { return }
        runtimeAccess?.requestRuntimeIntent(.signOut)
    }

    public func activationViewDidDisappear() {
        guard !isAuthorized else { return }
        cancel()
    }

    public func requestEmailCode() {
        guard let service, canRequestEmailCode else {
            emailBuffer.clear()
            codeBuffer.clear()
            code = ""
            state = service == nil ? .locked : .failed(.invalidInput)
            return
        }
        let body: Data
        do {
            body = try MacCommercialEmailServiceWire.encodeCodeRequest(email: email)
        } catch {
            emailBuffer.clear()
            codeBuffer.clear()
            code = ""
            state = .failed(.invalidInput)
            return
        }
        cancelTaskOnly()
        let token = beginOperation()
        requestID = nil
        emailBuffer.clear()
        codeBuffer.clear()
        email = ""
        code = ""
        state = .requestingEmailCode
        let bodyOwner = MacCommercialSensitiveDataOwner(body)
        pendingBodyOwner = bodyOwner
        task = Task { [weak self, service, bodyOwner] in
            defer {
                bodyOwner.clear()
                self?.clearPendingBody(bodyOwner)
            }
            do {
                let response = try await service.requestEmailCode(body: bodyOwner.snapshot())
                guard let self, self.isCurrent(token) else { return }
                self.requestID = response.requestID
                self.state = .awaitingEmailCode(requestID: response.requestID)
                self.emailBuffer.clear()
                self.codeBuffer.clear()
            } catch {
                guard let self, self.isCurrent(token) else { return }
                self.fail(.accountAuthentication)
            }
        }
    }

    public func verifyEmailCode() {
        guard let service,
              case .awaitingEmailCode = state,
              let requestID,
              Self.validCode(code) else {
            emailBuffer.clear()
            codeBuffer.clear()
            code = ""
            state = service == nil ? .locked : .failed(.invalidInput)
            return
        }
        let body: Data
        do {
            body = try MacCommercialEmailServiceWire.encodeSessionRequest(
                requestID: requestID,
                code: code
            )
        } catch {
            emailBuffer.clear()
            codeBuffer.clear()
            code = ""
            state = .failed(.invalidInput)
            return
        }
        cancelTaskOnly()
        let token = beginOperation()
        emailBuffer.clear()
        codeBuffer.clear()
        code = ""
        let bodyOwner = MacCommercialSensitiveDataOwner(body)
        pendingBodyOwner = bodyOwner
        task = Task { [weak self, service, bodyOwner] in
            defer {
                bodyOwner.clear()
                self?.clearPendingBody(bodyOwner)
            }
            do {
                _ = try await service.verifyEmailCode(body: bodyOwner.snapshot())
                guard let self, self.isCurrent(token) else { return }
                self.codeBuffer.clear()
                self.code = ""
                self.state = .accountAuthenticated
                self.task = nil
            } catch {
                guard let self, self.isCurrent(token) else { return }
                self.fail(self.failure(for: self.state))
            }
        }
    }

    /// Consumes the browser's untrusted URL return. Parsing is deliberately kept in the
    /// commercial owner; this method accepts one typed provider reference only after the user has
    /// explicitly opened checkout in the current authenticated account session.
    public func consumeCheckoutCallback(_ url: URL) {
        guard let callback = try? MacCommercialCheckoutCallback(url: url),
              checkoutCallbackArmed,
              state == .accountAuthenticated,
              !isAuthorized else {
            return
        }
        checkoutCallbackArmed = false
        pendingCheckoutCallback = callback
        beginAuthorization(callback: callback)
    }

    /// Restores a prior purchase, including historical ¥6/¥66 receipts preserved by the ledger.
    /// Current presentation remains ¥28/¥68. No browser value or
    /// local payment fact is accepted on this path; enrollment and signed-grant refresh remain the
    /// server-authoritative checks.
    public func restorePurchasedAccess() {
        guard canRestorePurchasedAccess else {
            state = service == nil ? .locked : .failed(.invalidInput)
            return
        }
        beginAuthorization(callback: nil)
    }

    public func cancel() {
        cancelTaskOnly()
        operation &+= 1
        generation &+= 1
        requestID = nil
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        service?.clearAccountSession()
        clearInputs()
        state = .locked
    }

    /// Deletes the authenticated account only after the service confirms the canonical 204
    /// response. The service owns server authorization and local grant/session removal; locking the
    /// provider then stops the source runtime through the normal entitlement projection.
    public func deleteAccount() {
        guard let service, canDeleteAccount else { return }
        let priorState = state
        cancelTaskOnly()
        let token = beginOperation()
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        state = .deletingAccount
        task = Task { [weak self, service, priorState] in
            do {
                try await service.deleteAccount()
                guard let self, self.isCurrent(token) else { return }
                self.requestID = nil
                self.pendingCheckoutCallback = nil
                self.checkoutCallbackArmed = false
                self.clearInputs()
                self.state = .locked
                self.accountDeletionFailed = false
                self.task = nil
            } catch {
                guard let self, self.isCurrent(token) else { return }
                self.checkoutCallbackArmed = false
                self.pendingCheckoutCallback = nil
                self.state = priorState
                self.accountDeletionFailed = true
                self.task = nil
            }
        }
    }

    public func openCheckout() {
        guard canOpenCheckout, let checkoutURL else { return }
        pendingCheckoutCallback = nil
        accountDeletionFailed = false
        checkoutCallbackArmed = checkoutOpener(checkoutURL)
    }

    private func beginAuthorization(callback: MacCommercialCheckoutCallback?) {
        guard let service, state == .accountAuthenticated else { return }
        cancelTaskOnly()
        let token = beginOperation()
        pendingCheckoutCallback = nil
        state = callback == nil ? .enrolling : .verifying
        task = Task { [weak self] in
            do {
                try await self?.completeAuthorization(
                    service: service,
                    callback: callback,
                    token: token
                )
            } catch {
                guard let self, self.isCurrent(token) else { return }
                self.fail(self.failure(for: self.state))
            }
        }
    }

    private func beginOperation() -> (operation: UInt64, generation: UInt64) {
        operation = operation == UInt64.max ? 1 : operation + 1
        generation = generation == UInt64.max ? 1 : generation + 1
        return (operation, generation)
    }

    private func isCurrent(_ token: (operation: UInt64, generation: UInt64)) -> Bool {
        token.operation == operation && token.generation == generation
    }

    private func cancelTaskOnly() {
        pendingBodyOwner?.clear()
        pendingBodyOwner = nil
        task?.cancel()
        task = nil
    }

    private func clearPendingBody(_ owner: MacCommercialSensitiveDataOwner) {
        owner.clear()
        if pendingBodyOwner === owner {
            pendingBodyOwner = nil
        }
    }

    private func fail(_ failure: CommercialAccessFailure) {
        service?.clearAccountSession()
        requestID = nil
        pendingCheckoutCallback = nil
        checkoutCallbackArmed = false
        accountDeletionFailed = false
        codeBuffer.clear()
        clearInputs()
        state = .failed(failure)
        task = nil
    }

    private func completeAuthorization(
        service: any MacCommercialActivationServicing,
        callback: MacCommercialCheckoutCallback?,
        token: (operation: UInt64, generation: UInt64)
    ) async throws {
        guard isCurrent(token) else { return }
        if let callback {
            state = .verifying
            _ = try await service.verifyCheckout(callback: callback)
        }
        guard isCurrent(token) else { return }
        state = .enrolling
        _ = try await service.enroll()
        guard isCurrent(token) else { return }
        state = .refreshing
        let grant = try await service.refresh(now: Date())
        guard isCurrent(token) else { return }
        pendingCheckoutCallback = nil
        state = .authorized(grant.grant)
        clearInputs()
        task = nil
    }

    private func clearInputs() {
        emailBuffer.clear()
        codeBuffer.clear()
        email = ""
        code = ""
    }

    private func failure(for state: CommercialAccessState) -> CommercialAccessFailure {
        switch state {
        case .verifying: return .paymentVerification
        case .enrolling: return .deviceEnrollment
        case .refreshing: return .grantRefresh
        case .deletingAccount: return .unavailable
        case .accountAuthenticated, .awaitingEmailCode, .requestingEmailCode:
            return .accountAuthentication
        case .locked, .authorized, .failed: return .unavailable
        }
    }

    private static func validEmail(_ value: String) -> Bool {
        MacCommercialEmailServiceWire.isValidEmail(value)
    }

    private static func validCode(_ value: String) -> Bool {
        value.utf8.count == 6 && value.utf8.allSatisfy { $0 >= 48 && $0 <= 57 }
    }

    deinit {
        pendingBodyOwner?.clear()
        task?.cancel()
        emailBuffer.clear()
        codeBuffer.clear()
    }
}
