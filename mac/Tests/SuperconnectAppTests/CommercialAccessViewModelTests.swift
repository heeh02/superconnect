import XCTest
import SuperconnectBaselineEntitlement
import SuperconnectMacCommercial
@testable import SuperconnectBaselineEntitlement
@testable import superconnect_app_standard

@MainActor
final class CommercialAccessViewModelTests: XCTestCase {
    func testCurrentPricesUse28And68WhileHistoricalPresentationIDsStayStable() {
        let offers = CommercialOfferingPresentation.current
        XCTAssertEqual(offers.map(\.id), ["supporter-6", "all-device-66", "custom-request-666"])
        XCTAssertEqual(offers.map(\.price), ["¥28", "¥68", "¥666"])
        XCTAssertTrue(offers[1].features.contains("继承全部 ¥28 能力"))
    }

    func testUnconfiguredServiceRemainsLockedAndCannotStartActivation() {
        let viewModel = CommercialAccessViewModel()

        XCTAssertEqual(viewModel.state, .locked)
        XCTAssertNil(viewModel.checkoutURL)
        XCTAssertFalse(viewModel.canRequestEmailCode)
        XCTAssertFalse(viewModel.canVerifyEmailCode)
        XCTAssertFalse(viewModel.canOpenCheckout)
        XCTAssertFalse(viewModel.canRestorePurchasedAccess)
    }

    func testRuntimeButtonsMapToExplicitSDKCommands() {
        let runtime = FakeRuntimeAccess()
        let viewModel = CommercialAccessViewModel(runtimeAccess: runtime)

        XCTAssertTrue(viewModel.isRuntimeMode)
        XCTAssertTrue(viewModel.canRequestRuntimeIntent)
        viewModel.ensureRuntimeAccess()
        viewModel.restoreRuntimeAccess()
        viewModel.manageRuntimeAccount()
        viewModel.signOutRuntime()

        XCTAssertEqual(
            runtime.intents,
            [.ensureAccess, .restoreAccess, .manageAccount, .signOut]
        )
    }

    func testCheckoutCallbackVerifiesTransactionThenAuthorizes() async {
        let service = FakeActivationService()
        let viewModel = CommercialAccessViewModel(
            service: service,
            checkoutOpener: { _ in true }
        )
        viewModel.email = "person@example.com"

        viewModel.requestEmailCode()
        await eventually { viewModel.state == .awaitingEmailCode(requestID: "em_request-1") }

        viewModel.code = "123456"
        viewModel.verifyEmailCode()
        await eventually { viewModel.state == .accountAuthenticated }

        viewModel.openCheckout()
        XCTAssertTrue(viewModel.checkoutCallbackAcceptanceArmed)
        viewModel.consumeCheckoutCallback(URL(string:
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!)
        await eventually { viewModel.state == .authorized(.supporter) }

        XCTAssertEqual(service.events, [
            "request-code",
            "verify-code",
            "verify-payment",
            "enroll",
            "refresh",
        ])
        XCTAssertEqual(service.transactionIDs, ["txn_0123456789abcdefghijklmnop"])
        XCTAssertTrue(viewModel.requestBodyOwnerIsEmpty)
    }

    func testLockedStateRejectsUnsolicitedCheckoutCallback() {
        let viewModel = CommercialAccessViewModel(service: FakeActivationService())

        viewModel.consumeCheckoutCallback(URL(string:
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!)

        XCTAssertFalse(viewModel.hasPendingCheckoutCallback)
    }

    func testEmailCodeSuccessWithoutAuthoritativePaymentCannotUnlock() async {
        let service = FakeActivationService()
        let viewModel = CommercialAccessViewModel(service: service)
        viewModel.email = "person@example.com"
        viewModel.requestEmailCode()
        await eventually { viewModel.state == .awaitingEmailCode(requestID: "em_request-1") }

        viewModel.code = "123456"
        viewModel.verifyEmailCode()
        await eventually { viewModel.state == .accountAuthenticated }

        XCTAssertNotEqual(viewModel.state, .authorized(.supporter))
        XCTAssertFalse(service.events.contains("refresh"))
        XCTAssertTrue(viewModel.requestBodyOwnerIsEmpty)
    }

    func testAccountAuthenticatedCanRestoreExistingPurchaseWithoutPayment() async {
        let service = FakeActivationService()
        let viewModel = CommercialAccessViewModel(service: service)
        viewModel.email = "person@example.com"
        viewModel.requestEmailCode()
        await eventually { viewModel.state == .awaitingEmailCode(requestID: "em_request-1") }

        viewModel.code = "123456"
        viewModel.verifyEmailCode()
        await eventually { viewModel.state == .accountAuthenticated }
        XCTAssertTrue(viewModel.canRestorePurchasedAccess)
        viewModel.restorePurchasedAccess()
        await eventually { viewModel.state == .authorized(.supporter) }
        XCTAssertEqual(service.events, ["request-code", "verify-code", "enroll", "refresh"])
    }

    func testPaymentFailureClearsSensitiveInputsAndRemainsLocked() async {
        let service = FakeActivationService(failPayment: true)
        let viewModel = CommercialAccessViewModel(
            service: service,
            checkoutOpener: { _ in true }
        )
        viewModel.email = "person@example.com"
        viewModel.requestEmailCode()
        await eventually { viewModel.state == .awaitingEmailCode(requestID: "em_request-1") }

        viewModel.code = "123456"
        viewModel.verifyEmailCode()
        await eventually { viewModel.state == .accountAuthenticated }
        viewModel.openCheckout()
        viewModel.consumeCheckoutCallback(URL(string:
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!)
        await eventually { viewModel.state == .failed(.paymentVerification) }

        XCTAssertEqual(viewModel.email, "")
        XCTAssertEqual(viewModel.code, "")
        XCTAssertTrue(viewModel.emailBufferIsEmpty)
        XCTAssertTrue(viewModel.codeBufferIsEmpty)
        XCTAssertFalse(viewModel.isAuthorized)
    }

    func testCancellationAndShutdownClearActivationBuffers() async {
        let service = FakeActivationService(delayFirstCodeRequest: true)
        let viewModel = CommercialAccessViewModel(service: service)
        viewModel.email = "person@example.com"
        viewModel.code = "123456"
        viewModel.requestEmailCode()
        XCTAssertEqual(viewModel.email, "")
        XCTAssertTrue(viewModel.codeBufferIsEmpty)
        XCTAssertFalse(viewModel.requestBodyOwnerIsEmpty)
        viewModel.cancel()
        service.releaseFirstCodeRequest()

        XCTAssertEqual(viewModel.state, .locked)
        XCTAssertEqual(viewModel.email, "")
        XCTAssertEqual(viewModel.code, "")
        XCTAssertTrue(viewModel.emailBufferIsEmpty)
        XCTAssertTrue(viewModel.codeBufferIsEmpty)
        XCTAssertTrue(viewModel.requestBodyOwnerIsEmpty)

        viewModel.email = "second@example.com"
        viewModel.code = "654321"
        viewModel.shutdown()
        XCTAssertEqual(viewModel.state, .locked)
        XCTAssertTrue(viewModel.emailBufferIsEmpty)
        XCTAssertTrue(viewModel.codeBufferIsEmpty)
    }

    func testLateCheckoutCallbackIsDroppedDuringDelayedDeletionAndAfter204() async {
        let service = FakeActivationService(delayAccountDeletion: true)
        let viewModel = CommercialAccessViewModel(
            service: service,
            checkoutOpener: { _ in true }
        )
        await authenticate(viewModel)

        viewModel.openCheckout()
        XCTAssertTrue(viewModel.checkoutCallbackAcceptanceArmed)
        XCTAssertTrue(viewModel.canDeleteAccount)
        viewModel.deleteAccount()
        await eventually { viewModel.isDeletingAccount }
        await eventually { service.hasPendingAccountDeletion }
        XCTAssertFalse(viewModel.checkoutCallbackAcceptanceArmed)

        let lateURL = URL(string:
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!
        viewModel.consumeCheckoutCallback(lateURL)
        XCTAssertFalse(viewModel.hasPendingCheckoutCallback)
        XCTAssertFalse(service.events.contains("verify-payment"))

        service.releaseAccountDeletion()
        await eventually { viewModel.state == .locked }
        viewModel.consumeCheckoutCallback(lateURL)
        XCTAssertFalse(viewModel.hasPendingCheckoutCallback)

        await authenticate(viewModel)
        viewModel.consumeCheckoutCallback(lateURL)
        XCTAssertFalse(viewModel.hasPendingCheckoutCallback)
        XCTAssertFalse(service.events.contains("verify-payment"))

        viewModel.openCheckout()
        XCTAssertTrue(viewModel.checkoutCallbackAcceptanceArmed)
        viewModel.consumeCheckoutCallback(URL(string:
            "superconnect://checkout?transactionId=txn_fresh0123456789abcdefghijkl"
        )!)
        await eventually { viewModel.state == .authorized(.supporter) }
        XCTAssertEqual(service.transactionIDs, ["txn_fresh0123456789abcdefghijkl"])
    }

    func testAccountDeletionFailureRestoresPriorStateButRequiresNewCheckoutOpen() async {
        let service = FakeActivationService(failAccountDeletion: true)
        let viewModel = CommercialAccessViewModel(
            service: service,
            checkoutOpener: { _ in true }
        )
        await authenticate(viewModel)

        viewModel.openCheckout()
        XCTAssertTrue(viewModel.checkoutCallbackAcceptanceArmed)
        viewModel.deleteAccount()
        await eventually {
            viewModel.state == .accountAuthenticated && viewModel.accountDeletionFailed
        }
        XCTAssertTrue(viewModel.canDeleteAccount)
        XCTAssertFalse(viewModel.checkoutCallbackAcceptanceArmed)

        let callback = URL(string:
            "superconnect://checkout?transactionId=txn_0123456789abcdefghijklmnop"
        )!
        viewModel.consumeCheckoutCallback(callback)
        XCTAssertFalse(service.events.contains("verify-payment"))

        viewModel.openCheckout()
        viewModel.consumeCheckoutCallback(callback)
        await eventually { viewModel.state == .authorized(.supporter) }
    }

    func testLateGenerationDoesNotReplaceCurrentActivationState() async {
        let service = FakeActivationService(delayFirstCodeRequest: true)
        let viewModel = CommercialAccessViewModel(service: service)
        viewModel.email = "first@example.com"
        viewModel.requestEmailCode()
        await eventually { service.requestBodies.count == 1 }
        viewModel.cancel()
        viewModel.email = "second@example.com"
        viewModel.requestEmailCode()
        service.releaseFirstCodeRequest()

        await eventually { viewModel.state == .awaitingEmailCode(requestID: "em_request-2") }
        XCTAssertEqual(viewModel.email, "")
        XCTAssertEqual(
            service.requestBodies.compactMap { String(data: $0, encoding: .utf8) },
            [#"{"email":"first@example.com"}"#, #"{"email":"second@example.com"}"#]
        )
    }

    private func eventually(
        _ predicate: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<100 {
            if predicate() { return }
            await Task.yield()
        }
        XCTFail("condition was not reached", file: file, line: line)
    }

    private func authenticate(_ viewModel: CommercialAccessViewModel) async {
        viewModel.email = "person@example.com"
        viewModel.requestEmailCode()
        await eventually {
            if case .awaitingEmailCode = viewModel.state { return true }
            return false
        }
        viewModel.code = "123456"
        viewModel.verifyEmailCode()
        await eventually { viewModel.state == .accountAuthenticated }
    }
}

@MainActor
private final class FakeRuntimeAccess: MacCommercialRuntimeAccessing {
    var canRequestRuntimeIntent = true
    var intents = [MacCommercialRuntimeIntent]()

    func requestRuntimeIntent(_ intent: MacCommercialRuntimeIntent) {
        intents.append(intent)
    }
}

@MainActor
private final class FakeActivationService: MacCommercialActivationServicing {
    let checkoutURL: URL? = URL(string: "https://checkout.example/superconnect")
    var events = [String]()
    var transactionIDs = [String]()
    var requestBodies = [Data]()
    var failPayment = false
    var failAccountDeletion = false
    var delayFirstCodeRequest = false
    var delayAccountDeletion = false
    private var firstCodeContinuation: CheckedContinuation<MacCommercialEmailCodeResponse, Error>?
    private var accountDeletionContinuation: CheckedContinuation<Void, Error>?

    init(
        failPayment: Bool = false,
        delayFirstCodeRequest: Bool = false,
        failAccountDeletion: Bool = false,
        delayAccountDeletion: Bool = false
    ) {
        self.failPayment = failPayment
        self.delayFirstCodeRequest = delayFirstCodeRequest
        self.failAccountDeletion = failAccountDeletion
        self.delayAccountDeletion = delayAccountDeletion
    }

    func requestEmailCode(body: Data) async throws -> MacCommercialEmailCodeResponse {
        events.append("request-code")
        requestBodies.append(body)
        if delayFirstCodeRequest && events.filter({ $0 == "request-code" }).count == 1 {
            return try await withCheckedThrowingContinuation { firstCodeContinuation = $0 }
        }
        return MacCommercialEmailCodeResponse(
            requestID: events.filter({ $0 == "request-code" }).count == 1 ? "em_request-1" : "em_request-2",
            expiresAtUnixSeconds: 2_000_000_600,
            resendAfterUnixSeconds: 2_000_000_060
        )
    }

    func verifyEmailCode(body: Data) async throws -> MacCommercialEmailSessionResponse {
        events.append("verify-code")
        return MacCommercialEmailSessionResponse(
            sessionToken: "opaque-session",
            expiresAtUnixSeconds: 2_000_000_900
        )
    }

    func verifyDirectCheckout(sessionID: String) async throws -> MacCommercialStoreVerificationReceipt {
        events.append("verify-payment")
        transactionIDs.append(sessionID)
        if failPayment { throw MacCommercialEmailActivationError.paymentUnverified }
        return MacCommercialStoreVerificationReceipt(
            verified: true,
            changed: true,
            authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    func enroll() async throws -> MacCommercialEnrollmentReceipt {
        events.append("enroll")
        return MacCommercialEnrollmentReceipt(
            deviceThumbprintSHA256: Data(repeating: 0x11, count: 32),
            changed: true,
            authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_000)
        )
    }

    func refresh(now: Date) async throws -> VerifiedCommercialGrant {
        events.append("refresh")
        return VerifiedCommercialGrant(
            grant: .supporter,
            validity: .online,
            issuedAt: Date(timeIntervalSince1970: 2_000_000_000),
            expiresAt: Date(timeIntervalSince1970: 2_000_001_000),
            offlineGraceUntil: Date(timeIntervalSince1970: 2_000_002_000),
            grantVersion: 1
        )
    }

    func clearAccountSession() {}

    func deleteAccount() async throws {
        events.append("delete-account")
        if delayAccountDeletion {
            try await withCheckedThrowingContinuation { accountDeletionContinuation = $0 }
        }
        if failAccountDeletion { throw MacCommercialAccountDeletionError.invalidResponse }
    }

    func releaseFirstCodeRequest() {
        firstCodeContinuation?.resume(returning: MacCommercialEmailCodeResponse(
            requestID: "em_request-1",
            expiresAtUnixSeconds: 2_000_000_600,
            resendAfterUnixSeconds: 2_000_000_060
        ))
        firstCodeContinuation = nil
    }

    func releaseAccountDeletion() {
        accountDeletionContinuation?.resume(returning: ())
        accountDeletionContinuation = nil
    }

    var hasPendingAccountDeletion: Bool { accountDeletionContinuation != nil }
}
