import Foundation
import SuperconnectBaselineEntitlement

public struct MacCommercialStoreVerificationReceipt: Equatable, Sendable {
    public let verified: Bool
    public let changed: Bool
    public let authenticatedServerTime: Date

    public init(verified: Bool, changed: Bool, authenticatedServerTime: Date) {
        self.verified = verified
        self.changed = changed
        self.authenticatedServerTime = authenticatedServerTime
    }
}

@MainActor
public protocol MacCommercialEmailTransporting: AnyObject {
    func requestEmailCode(_ body: Data) async throws -> Data
    func createEmailSession(_ body: Data) async throws -> Data
}

@MainActor
public protocol MacCommercialStoreVerifying: AnyObject {
    func submitStoreVerification(_ body: Data) async throws -> Data
}

@MainActor
public protocol MacCommercialActivationServicing: AnyObject {
    var checkoutURL: URL? { get }
    func requestEmailCode(body: Data) async throws -> MacCommercialEmailCodeResponse
    func verifyEmailCode(body: Data) async throws -> MacCommercialEmailSessionResponse
    func verifyDirectCheckout(sessionID: String) async throws -> MacCommercialStoreVerificationReceipt
    func verifyCheckout(callback: MacCommercialCheckoutCallback) async throws
        -> MacCommercialStoreVerificationReceipt
    func enroll() async throws -> MacCommercialEnrollmentReceipt
    func refresh(now: Date) async throws -> VerifiedCommercialGrant
    func clearAccountSession()
    func deleteAccount() async throws
}

public extension MacCommercialActivationServicing {
    /// Typed callback entry point. The default keeps existing service doubles source-compatible;
    /// concrete production services still perform the same server-side verification below.
    func verifyCheckout(callback: MacCommercialCheckoutCallback) async throws
        -> MacCommercialStoreVerificationReceipt {
        try await verifyDirectCheckout(sessionID: callback.transactionID)
    }
}

@MainActor
public final class MacCommercialActivationService: MacCommercialActivationServicing {
    public let checkoutURL: URL?
    private let emailTransport: any MacCommercialEmailTransporting
    private let storeVerifier: any MacCommercialStoreVerifying
    private let exchange: MacCommercialLicenseExchange
    private let accountSession: MacCommercialAccountSessionAuthorizer
    private let accountDeleter: any MacCommercialAccountDeleting

    public init(
        checkoutURL: URL?,
        emailTransport: any MacCommercialEmailTransporting,
        storeVerifier: any MacCommercialStoreVerifying,
        exchange: MacCommercialLicenseExchange,
        accountSession: MacCommercialAccountSessionAuthorizer,
        accountDeleter: any MacCommercialAccountDeleting
    ) {
        self.checkoutURL = checkoutURL
        self.emailTransport = emailTransport
        self.storeVerifier = storeVerifier
        self.exchange = exchange
        self.accountSession = accountSession
        self.accountDeleter = accountDeleter
    }

    public func requestEmailCode(body: Data) async throws -> MacCommercialEmailCodeResponse {
        var body = body
        defer { Self.wipe(&body) }
        let response = try await emailTransport.requestEmailCode(body)
        return try MacCommercialEmailServiceWire.decodeCodeResponse(response)
    }

    public func verifyEmailCode(body: Data) async throws -> MacCommercialEmailSessionResponse {
        var body = body
        defer { Self.wipe(&body) }
        let response = try await emailTransport.createEmailSession(body)
        let session = try MacCommercialEmailServiceWire.decodeSessionResponse(response)
        try accountSession.accept(session)
        return session
    }

    public func verifyDirectCheckout(sessionID: String) async throws -> MacCommercialStoreVerificationReceipt {
        let body = try MacCommercialLicenseServiceWire.encodeStoreVerification(
            checkoutSessionID: sessionID
        )
        let response = try await storeVerifier.submitStoreVerification(body)
        let receipt = try MacCommercialLicenseServiceWire.decodeStoreVerification(response)
        guard receipt.verified else {
            throw MacCommercialEmailActivationError.paymentUnverified
        }
        return receipt
    }

    public func enroll() async throws -> MacCommercialEnrollmentReceipt {
        try await exchange.enroll()
    }

    public func refresh(now: Date = Date()) async throws -> VerifiedCommercialGrant {
        try await exchange.refresh(now: now)
    }

    public func clearAccountSession() {
        accountSession.clear()
    }

    public func deleteAccount() async throws {
        let response = try await accountDeleter.deleteAccount(
            MacCommercialAccountDeletionWire.encodeRequest()
        )
        try MacCommercialAccountDeletionWire.validateResponse(response)
        try exchange.clearLocalGrant()
        try accountSession.clearForDeletion()
    }

    private static func wipe(_ body: inout Data) {
        _ = body.withUnsafeMutableBytes { rawBuffer in
            rawBuffer.initializeMemory(as: UInt8.self, repeating: 0)
        }
        body.removeAll(keepingCapacity: false)
    }
}
