import Foundation
import XCTest
import SuperconnectBaselineEntitlement
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialAccountDeletionTests: XCTestCase {
    func testDeletionWireIsExactAndOnlyAcceptsEmptySuccessBody() throws {
        XCTAssertEqual(
            MacCommercialAccountDeletionWire.encodeRequest(),
            Data(#"{"confirm":true}"#.utf8)
        )
        XCTAssertNoThrow(try MacCommercialAccountDeletionWire.validateResponse(Data()))
        XCTAssertThrowsError(try MacCommercialAccountDeletionWire.validateResponse(Data("{}".utf8))) {
            XCTAssertEqual($0 as? MacCommercialAccountDeletionError, .invalidResponse)
        }
    }

    func testHTTPTransportAuthorizesExactDeleteAndAccepts204WithoutContentType() async throws {
        let endpoints = try endpoints()
        let authorizer = RecordingAuthorizer()
        let client = RecordingClient(
            response: (Data(), try XCTUnwrap(HTTPURLResponse(
                url: endpoints.accountDeleteURL,
                statusCode: 204,
                httpVersion: "HTTP/1.1",
                headerFields: nil
            )))
        )
        let transport = MacCommercialLicenseHTTPTransport(
            endpoints: endpoints,
            authorizer: authorizer,
            client: client
        )

        let response = try await transport.deleteAccount(
            MacCommercialAccountDeletionWire.encodeRequest()
        )

        XCTAssertTrue(response.isEmpty)
        XCTAssertEqual(authorizer.calls, 1)
        let request = try XCTUnwrap(client.request)
        XCTAssertEqual(request.url, endpoints.accountDeleteURL)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.httpBody, Data(#"{"confirm":true}"#.utf8))
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer test-session")
    }

    func testHTTPTransportRejectsNon204AndNonEmpty204Body() async throws {
        let endpoints = try endpoints()
        for (status, body, expected) in [
            (200, Data(), MacCommercialLicenseHTTPError.status(200)),
            (204, Data("unexpected".utf8), MacCommercialLicenseHTTPError.responseSize),
        ] as [(Int, Data, MacCommercialLicenseHTTPError)] {
            let client = RecordingClient(response: (
                body,
                try XCTUnwrap(HTTPURLResponse(
                    url: endpoints.accountDeleteURL,
                    statusCode: status,
                    httpVersion: "HTTP/1.1",
                    headerFields: nil
                ))
            ))
            let transport = MacCommercialLicenseHTTPTransport(
                endpoints: endpoints,
                authorizer: RecordingAuthorizer(),
                client: client
            )
            do {
                _ = try await transport.deleteAccount(
                    MacCommercialAccountDeletionWire.encodeRequest()
                )
                XCTFail("invalid account deletion response must fail")
            } catch {
                XCTAssertEqual(error as? MacCommercialLicenseHTTPError, expected)
            }
        }
    }

    func testSuccessfulDeletionClearsSessionGrantAndProviderOnlyAfter204() async throws {
        let provider = StandardEntitlementProvider(.supporter)
        let cache = GrantCache()
        let fence = DeletionFence()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime,
            transport: NoopCommercialTransport(),
            audience: "com.superconnect.mac"
        )
        let sessionStore = AccountSessionStore()
        let accountSession = MacCommercialAccountSessionAuthorizer(
            store: sessionStore,
            now: { Date(timeIntervalSince1970: 2_000_000_000) }
        )
        try accountSession.accept(MacCommercialEmailSessionResponse(
            sessionToken: "opaque-session",
            expiresAtUnixSeconds: 2_000_000_100
        ))
        let deleter = AccountDeleter()
        let service = MacCommercialActivationService(
            checkoutURL: nil,
            emailTransport: NoopCommercialTransport(),
            storeVerifier: NoopCommercialTransport(),
            exchange: exchange,
            accountSession: accountSession,
            accountDeleter: deleter
        )

        try await service.deleteAccount()

        XCTAssertEqual(deleter.bodies, [Data(#"{"confirm":true}"#.utf8)])
        XCTAssertNil(sessionStore.session)
        XCTAssertNil(cache.record)
        XCTAssertEqual(provider.current, .locked)
    }

    func testFailedDeletionKeepsLocalSessionGrantAndProvider() async throws {
        let provider = StandardEntitlementProvider(.supporter)
        let cache = GrantCache()
        let fence = DeletionFence()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime,
            transport: NoopCommercialTransport(),
            audience: "com.superconnect.mac"
        )
        let sessionStore = AccountSessionStore()
        let accountSession = MacCommercialAccountSessionAuthorizer(
            store: sessionStore,
            now: { Date(timeIntervalSince1970: 2_000_000_000) }
        )
        try accountSession.accept(MacCommercialEmailSessionResponse(
            sessionToken: "opaque-session",
            expiresAtUnixSeconds: 2_000_000_100
        ))
        let deleter = AccountDeleter(error: URLError(.cannotConnectToHost))
        let service = MacCommercialActivationService(
            checkoutURL: nil,
            emailTransport: NoopCommercialTransport(),
            storeVerifier: NoopCommercialTransport(),
            exchange: exchange,
            accountSession: accountSession,
            accountDeleter: deleter
        )

        do {
            try await service.deleteAccount()
            XCTFail("failed deletion must be reported")
        } catch {
            XCTAssertEqual((sessionStore.session)?.sessionToken, "opaque-session")
            XCTAssertNotNil(cache.record)
            XCTAssertEqual(provider.current, .supporter)
        }
    }

    func testDeletionFenceBlocksStaleGrantAcrossRuntimeRestart() throws {
        let fence = DeletionFence(deleted: true)
        let cache = GrantCache()
        let firstProvider = StandardEntitlementProvider(.supporter)
        let firstRuntime = try MacCommercialAccessRuntime(
            provider: firstProvider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try firstRuntime.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deleted)
        }
        XCTAssertEqual(firstProvider.current, .locked)
        XCTAssertNotNil(cache.record)

        let restartedProvider = StandardEntitlementProvider(.supporter)
        let restartedRuntime = try MacCommercialAccessRuntime(
            provider: restartedProvider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )
        XCTAssertThrowsError(try restartedRuntime.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deleted)
        }
        XCTAssertEqual(restartedProvider.current, .locked)
    }

    func testDeletionFenceFailureStillRemovesCacheAndLocks() throws {
        let fence = DeletionFence(setError: MacCommercialAccessFenceError.malformed)
        let cache = GrantCache()
        let provider = StandardEntitlementProvider(.supporter)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.revokeLocalGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deletionFence)
        }
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNil(cache.record)
        XCTAssertFalse(fence.deleted)

        let bothFailFence = DeletionFence(
            isSetError: MacCommercialAccessFenceError.malformed,
            setError: MacCommercialAccessFenceError.malformed
        )
        let bothFailCache = GrantCache(removeError: MacCommercialGrantCacheError.invalid)
        let bothFailProvider = StandardEntitlementProvider(.supporter)
        let bothFailRuntime = try MacCommercialAccessRuntime(
            provider: bothFailProvider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: bothFailCache,
            fence: bothFailFence
        )
        XCTAssertThrowsError(try bothFailRuntime.revokeLocalGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deletionFence)
        }
        XCTAssertEqual(bothFailProvider.current, .locked)
        XCTAssertNotNil(bothFailCache.record)
        XCTAssertFalse(bothFailFence.deleted)
        let restartedProvider = StandardEntitlementProvider(.supporter)
        let restarted = try MacCommercialAccessRuntime(
            provider: restartedProvider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: bothFailCache,
            fence: bothFailFence
        )
        XCTAssertThrowsError(try restarted.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deletionFence)
        }
        XCTAssertEqual(restartedProvider.current, .locked)
    }

    func testCacheRemovalFailureLeavesFenceSetAndProviderLocked() throws {
        let fence = DeletionFence()
        let cache = GrantCache(removeError: MacCommercialGrantCacheError.invalid)
        let provider = StandardEntitlementProvider(.supporter)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.revokeLocalGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .cache)
        }
        XCTAssertEqual(provider.current, .locked)
        XCTAssertTrue(fence.deleted)
        XCTAssertNotNil(cache.record)
    }

    func testVerifiedGrantClearsFenceOnlyAfterCacheStoreSucceeds() throws {
        let vector = try loadGrantVector()
        let fence = DeletionFence(deleted: true, revoked: true)
        let cache = GrantCache()
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try vectorConfiguration(vector),
            keyStore: KeyStore(identity: MacCommercialDeviceIdentity(
                publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        let verified = try runtime.acceptAuthenticatedServerGrant(
            token: Data(vector.token.utf8),
            authenticatedServerTime: Date(timeIntervalSince1970: Double(vector.lastTrustedServerUnixSeconds)),
            now: Date(timeIntervalSince1970: Double(vector.wallClockUnixSeconds))
        )

        XCTAssertEqual(verified.grant, .supporter)
        XCTAssertFalse(fence.deleted)
        XCTAssertFalse(fence.revoked)
        XCTAssertEqual(provider.current, .supporter)
    }

    func testVerifiedGrantKeepsFenceWhenCacheStoreFails() throws {
        let vector = try loadGrantVector()
        let fence = DeletionFence(deleted: true)
        let cache = GrantCache(storeError: MacCommercialGrantCacheError.invalid)
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try vectorConfiguration(vector),
            keyStore: KeyStore(identity: MacCommercialDeviceIdentity(
                publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.acceptAuthenticatedServerGrant(
            token: Data(vector.token.utf8),
            authenticatedServerTime: Date(timeIntervalSince1970: Double(vector.lastTrustedServerUnixSeconds)),
            now: Date(timeIntervalSince1970: Double(vector.wallClockUnixSeconds))
        )) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .cache)
        }
        XCTAssertTrue(fence.deleted)
        XCTAssertEqual(provider.current, .locked)
    }

    func testVerifiedGrantFenceClearFailureKeepsGrantLocked() throws {
        let vector = try loadGrantVector()
        let fence = DeletionFence(deleted: true, clearError: MacCommercialAccessFenceError.malformed)
        let cache = GrantCache()
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try vectorConfiguration(vector),
            keyStore: KeyStore(identity: MacCommercialDeviceIdentity(
                publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.acceptAuthenticatedServerGrant(
            token: Data(vector.token.utf8),
            authenticatedServerTime: Date(timeIntervalSince1970: Double(vector.lastTrustedServerUnixSeconds)),
            now: Date(timeIntervalSince1970: Double(vector.wallClockUnixSeconds))
        )) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deletionFence)
        }
        XCTAssertTrue(fence.deleted)
        XCTAssertNotNil(cache.record)
        XCTAssertEqual(provider.current, .locked)
    }

    func testSessionRemovalFailureIsSurfacedAfterFenceAndGrantCleanup() async throws {
        let fence = DeletionFence()
        let cache = GrantCache()
        let provider = StandardEntitlementProvider(.supporter)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configuration(),
            keyStore: KeyStore(),
            cache: cache,
            fence: fence
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime,
            transport: NoopCommercialTransport(),
            audience: "com.superconnect.mac"
        )
        let sessionStore = AccountSessionStore(
            removeError: MacCommercialAccountSessionError.unavailable
        )
        let accountSession = MacCommercialAccountSessionAuthorizer(
            store: sessionStore,
            now: { Date(timeIntervalSince1970: 2_000_000_000) }
        )
        try accountSession.accept(MacCommercialEmailSessionResponse(
            sessionToken: "opaque-session",
            expiresAtUnixSeconds: 2_000_000_100
        ))
        let service = MacCommercialActivationService(
            checkoutURL: nil,
            emailTransport: NoopCommercialTransport(),
            storeVerifier: NoopCommercialTransport(),
            exchange: exchange,
            accountSession: accountSession,
            accountDeleter: AccountDeleter()
        )

        do {
            try await service.deleteAccount()
            XCTFail("session cleanup failure must be reported")
        } catch {
            XCTAssertEqual(error as? MacCommercialAccountSessionError, .unavailable)
        }
        XCTAssertTrue(fence.deleted)
        XCTAssertNil(cache.record)
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNotNil(sessionStore.session)
    }

    private func endpoints() throws -> MacCommercialLicenseServiceEndpoints {
        try MacCommercialLicenseServiceEndpoints(refreshURL: XCTUnwrap(URL(
            string: "https://license.example/v1/grants/refresh"
        )))
    }

    private func configuration() throws -> MacCommercialLicenseConfiguration {
        try JSONDecoder().decode(MacCommercialLicenseConfiguration.self, from: Data("""
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"https://license.example",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://license.example/v1/grants/refresh",
          "verificationKeys":[{
            "kid":"test",
            "publicKeySEC1Base64URL":"BDrasV1mJWvxXNcWA1s_BBRE5RL-0d1k1Lp1WX0g42bxVG0skKg-uroBWVCZ5fP_u9M4THSU3mdZ_dXmXvrpzGc"
          }]
        }
        """.utf8))
    }

    private func loadGrantVector() throws -> GrantVector {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try JSONDecoder().decode(
            GrantVector.self,
            from: Data(contentsOf: repository.appendingPathComponent(
                "commercial/test-vectors/sc-license-v1.json"
            ))
        )
    }

    private func vectorConfiguration(_ vector: GrantVector) throws -> MacCommercialLicenseConfiguration {
        try JSONDecoder().decode(MacCommercialLicenseConfiguration.self, from: Data("""
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"\(vector.issuer)",
          "audience":"\(vector.audience)",
          "refreshUrl":"https://license.superconnect.example/v1/grants/refresh",
          "verificationKeys":[{
            "kid":"test-key-1",
            "publicKeySEC1Base64URL":"\(try Data(strictHex: vector.publicKeySEC1Hex).base64URL)"
          }]
        }
        """.utf8))
    }
}

private struct GrantVector: Decodable {
    let audience: String
    let deviceKeyThumbprintHex: String
    let issuer: String
    let lastTrustedServerUnixSeconds: UInt64
    let publicKeySEC1Hex: String
    let token: String
    let wallClockUnixSeconds: UInt64
}

@MainActor
private final class RecordingAuthorizer: MacCommercialRequestAuthorizing {
    private(set) var calls = 0

    func authorize(_ request: URLRequest) async throws -> URLRequest {
        calls += 1
        var authorized = request
        authorized.setValue("Bearer test-session", forHTTPHeaderField: "Authorization")
        return authorized
    }
}

@MainActor
private final class RecordingClient: MacCommercialHTTPPerforming {
    let response: (Data, HTTPURLResponse)
    private(set) var request: URLRequest?

    init(response: (Data, HTTPURLResponse)) { self.response = response }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        self.request = request
        return response
    }
}

@MainActor
private final class AccountDeleter: MacCommercialAccountDeleting {
    let error: Error?
    private(set) var bodies = [Data]()

    init(error: Error? = nil) { self.error = error }

    func deleteAccount(_ body: Data) async throws -> Data {
        bodies.append(body)
        if let error { throw error }
        return Data()
    }
}

@MainActor
private final class NoopCommercialTransport:
    MacCommercialEmailTransporting,
    MacCommercialStoreVerifying,
    MacCommercialLicenseTransporting {
    func requestEmailCode(_ body: Data) async throws -> Data { Data() }
    func createEmailSession(_ body: Data) async throws -> Data { Data() }
    func submitStoreVerification(_ body: Data) async throws -> Data { Data() }
    func requestChallenge(_ body: Data) async throws -> Data { Data() }
    func submitEnrollment(_ body: Data) async throws -> Data { Data() }
    func submitRefresh(_ body: Data) async throws -> Data { Data() }
}

private final class AccountSessionStore: MacCommercialAccountSessionStoring {
    var session: MacCommercialEmailSessionResponse?
    let removeError: Error?

    init(removeError: Error? = nil) { self.removeError = removeError }

    func load() -> MacCommercialEmailSessionResponse? { session }
    func store(_ session: MacCommercialEmailSessionResponse) throws { self.session = session }
    func remove() throws {
        if let removeError { throw removeError }
        session = nil
    }
}

private final class GrantCache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    let storeError: Error?
    let removeError: Error?

    init(
        record: MacCommercialCachedGrant? = MacCommercialCachedGrant(
            token: Data("cached".utf8),
            deviceThumbprintSHA256: Data(repeating: 0x11, count: 32),
            lastTrustedServerUnixSeconds: 2_000_000_000
        ),
        storeError: Error? = nil,
        removeError: Error? = nil
    ) {
        self.record = record
        self.storeError = storeError
        self.removeError = removeError
    }

    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) throws {
        if let storeError { throw storeError }
        self.record = record
    }
    func remove() throws {
        if let removeError { throw removeError }
        record = nil
    }
}

private final class KeyStore: MacCommercialDeviceKeyProviding {
    let identity: MacCommercialDeviceIdentity

    init(identity: MacCommercialDeviceIdentity = MacCommercialDeviceIdentity(
        publicKeySEC1: Data(repeating: 0x04, count: 65),
        thumbprintSHA256: Data(repeating: 0x11, count: 32)
    )) {
        self.identity = identity
    }

    func loadOrCreate() throws -> MacCommercialDeviceIdentity {
        identity
    }

    func sign(_ challenge: Data) throws -> Data { challenge }
}

final class AccountDeletionTestFence: MacCommercialAccessFencing {
    var deleted: Bool
    var revoked: Bool
    let isSetError: Error?
    let setError: Error?
    let clearError: Error?
    let revocationIsSetError: Error?
    let revocationSetError: Error?
    let revocationClearError: Error?

    init(
        deleted: Bool = false,
        revoked: Bool = false,
        isSetError: Error? = nil,
        setError: Error? = nil,
        clearError: Error? = nil,
        revocationIsSetError: Error? = nil,
        revocationSetError: Error? = nil,
        revocationClearError: Error? = nil
    ) {
        self.deleted = deleted
        self.revoked = revoked
        self.isSetError = isSetError
        self.setError = setError
        self.clearError = clearError
        self.revocationIsSetError = revocationIsSetError
        self.revocationSetError = revocationSetError
        self.revocationClearError = revocationClearError
    }

    func isDeletionSet() throws -> Bool {
        if let isSetError { throw isSetError }
        return deleted
    }

    func setDeletion() throws {
        if let setError { throw setError }
        deleted = true
    }

    func clearDeletion() throws {
        if let clearError { throw clearError }
        deleted = false
    }

    func isRevocationSet() throws -> Bool {
        if let revocationIsSetError { throw revocationIsSetError }
        return revoked
    }

    func setRevocation() throws {
        if let revocationSetError { throw revocationSetError }
        revoked = true
    }

    func clearRevocation() throws {
        if let revocationClearError { throw revocationClearError }
        revoked = false
    }
}

private typealias DeletionFence = AccountDeletionTestFence

private extension Data {
    init(strictHex: String) throws {
        guard strictHex.count.isMultiple(of: 2), strictHex.allSatisfy({ $0.isHexDigit }) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var output = Data(capacity: strictHex.count / 2)
        var index = strictHex.startIndex
        while index < strictHex.endIndex {
            let next = strictHex.index(index, offsetBy: 2)
            guard let byte = UInt8(strictHex[index..<next], radix: 16) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            output.append(byte)
            index = next
        }
        self = output
    }

    var base64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
