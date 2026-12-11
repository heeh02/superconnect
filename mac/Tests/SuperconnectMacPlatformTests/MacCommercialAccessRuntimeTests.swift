import Foundation
import XCTest
import SuperconnectBaselineEntitlement
@testable import SuperconnectMacCommercial

final class MacCommercialAccessRuntimeTests: XCTestCase {
    private struct Vector: Decodable {
        let issuer: String
        let audience: String
        let wallClockUnixSeconds: UInt64
        let lastTrustedServerUnixSeconds: UInt64
        let deviceKeyThumbprintHex: String
        let publicKeySEC1Hex: String
        let token: String
    }

    func testCachedSignedGrantIsTheOnlyUnlockInput() throws {
        let vector = try loadVector()
        let thumbprint = try Data(strictHex: vector.deviceKeyThumbprintHex)
        let cache = FakeCache(record: MacCommercialCachedGrant(
            token: Data(vector.token.utf8),
            deviceThumbprintSHA256: thumbprint,
            lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
        ))
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: thumbprint
            )),
            cache: cache,
            fence: AccountDeletionTestFence()
        )
        let verified = try runtime.restoreCachedGrant(now: Date(
            timeIntervalSince1970: TimeInterval(vector.wallClockUnixSeconds)
        ))
        XCTAssertEqual(verified.grant, .supporter)
        XCTAssertEqual(provider.current, .supporter)
        XCTAssertFalse(cache.removed)
    }

    func testDeviceMismatchDeletesCacheAndLocks() throws {
        let vector = try loadVector()
        let cache = FakeCache(record: MacCommercialCachedGrant(
            token: Data(vector.token.utf8),
            deviceThumbprintSHA256: Data(repeating: 0x45, count: 32),
            lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
        ))
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: Data(repeating: 0x44, count: 32)
            )),
            cache: cache,
            fence: AccountDeletionTestFence()
        )
        XCTAssertThrowsError(try runtime.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .deviceBinding)
        }
        XCTAssertTrue(cache.removed)
        XCTAssertEqual(provider.current, .locked)
    }

    func testGenericRevocationRemovesGrantWithoutSettingDeletionFence() throws {
        let vector = try loadVector()
        let cache = FakeCache(record: MacCommercialCachedGrant(
            token: Data(vector.token.utf8),
            deviceThumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex),
            lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
        ))
        let fence = AccountDeletionTestFence()
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        let result = try runtime.lockAndRemoveLocalGrant()

        XCTAssertEqual(result, .init(fencePersisted: true, cacheRemoved: true))
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNil(cache.record)
        XCTAssertTrue(cache.removed)
        XCTAssertFalse(fence.deleted)
        XCTAssertTrue(fence.revoked)
    }

    func testGenericRevocationCacheFailureRetainsFenceAndRetryState() throws {
        let vector = try loadVector()
        let cache = FakeCache(
            record: MacCommercialCachedGrant(
                token: Data(vector.token.utf8),
                deviceThumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex),
                lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
            ),
            removeError: MacCommercialGrantCacheError.invalid
        )
        let fence = AccountDeletionTestFence()
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        let result = try runtime.lockAndRemoveLocalGrant()
        XCTAssertEqual(result, .init(fencePersisted: true, cacheRemoved: false))
        XCTAssertTrue(result.needsRetry)
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNotNil(cache.record)
        XCTAssertFalse(fence.deleted)
        XCTAssertTrue(fence.revoked)
    }

    func testGenericRevocationFenceFailureStillRemovesCacheAndStaysLockedOnRestart() throws {
        let vector = try loadVector()
        let cache = FakeCache(record: MacCommercialCachedGrant(
            token: Data(vector.token.utf8),
            deviceThumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex),
            lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
        ))
        let fence = AccountDeletionTestFence(
            revocationSetError: MacCommercialAccessFenceError.malformed
        )
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        let result = try runtime.lockAndRemoveLocalGrant()
        XCTAssertEqual(result, .init(fencePersisted: false, cacheRemoved: true))
        XCTAssertTrue(result.needsRetry)
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNil(cache.record)
        XCTAssertFalse(fence.deleted)
        XCTAssertFalse(fence.revoked)

        let restartedProvider = StandardEntitlementProvider(.allDevice)
        let restarted = try MacCommercialAccessRuntime(
            provider: restartedProvider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )
        XCTAssertThrowsError(try restarted.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .cache)
        }
        XCTAssertEqual(restartedProvider.current, .locked)
    }

    func testGenericRevocationBothFailuresNeverRestoreCachedAuthorization() throws {
        let vector = try loadVector()
        let storageError = MacCommercialAccessFenceError.malformed
        let cache = FakeCache(
            record: MacCommercialCachedGrant(
                token: Data(vector.token.utf8),
                deviceThumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex),
                lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
            ),
            removeError: MacCommercialGrantCacheError.invalid
        )
        let fence = AccountDeletionTestFence(
            revocationIsSetError: storageError,
            revocationSetError: storageError
        )
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.lockAndRemoveLocalGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .revocationCleanup)
        }
        XCTAssertEqual(provider.current, .locked)
        XCTAssertNotNil(cache.record)
        XCTAssertFalse(fence.deleted)

        let restartedProvider = StandardEntitlementProvider(.allDevice)
        let restarted = try MacCommercialAccessRuntime(
            provider: restartedProvider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )
        XCTAssertThrowsError(try restarted.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .revocationFence)
        }
        XCTAssertEqual(restartedProvider.current, .locked)
    }

    func testExplicitDeletionCleanupCanRetryAfterCacheFailure() throws {
        let vector = try loadVector()
        let cache = FakeCache(
            record: MacCommercialCachedGrant(
                token: Data(vector.token.utf8),
                deviceThumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex),
                lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
            ),
            removeError: MacCommercialGrantCacheError.invalid
        )
        let fence = AccountDeletionTestFence()
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: try Data(strictHex: vector.deviceKeyThumbprintHex)
            )),
            cache: cache,
            fence: fence
        )

        XCTAssertThrowsError(try runtime.completeExplicitAccountDeletion()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .cache)
        }
        XCTAssertTrue(fence.deleted)
        XCTAssertFalse(fence.revoked)
        XCTAssertNotNil(cache.record)
        XCTAssertEqual(provider.current, .locked)

        cache.removeError = nil
        try runtime.completeExplicitAccountDeletion()
        XCTAssertTrue(fence.deleted)
        XCTAssertFalse(fence.revoked)
        XCTAssertNil(cache.record)
    }

    func testUnconfiguredAndExampleProductionConfigurationsFailClosed() throws {
        let unconfiguredData = Data("""
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"UNCONFIGURED",
          "issuer":null,
          "audience":"com.superconnect.mac",
          "refreshUrl":null,
          "checkoutUrl":null,
          "verificationKeys":[]
        }
        """.utf8)
        let unconfigured = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: unconfiguredData
        )
        let provider = StandardEntitlementProvider(.allDevice)
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: unconfigured,
            keyStore: FakeKeyStore(identity: .init(
                publicKeySEC1: Data(repeating: 0x04, count: 65),
                thumbprintSHA256: Data(repeating: 0x44, count: 32)
            )),
            cache: FakeCache(record: nil),
            fence: AccountDeletionTestFence()
        )
        XCTAssertEqual(provider.current, .locked)
        XCTAssertThrowsError(try runtime.restoreCachedGrant()) {
            XCTAssertEqual($0 as? MacCommercialAccessError, .unconfigured)
        }

        let vector = try loadVector()
        let example = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"PRODUCTION",
          "issuer":"https://license.example.com",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://license.example.com/v1/grants/refresh",
          "verificationKeys":[{"kid":"test","publicKeySEC1Base64URL":"\(try Data(strictHex: vector.publicKeySEC1Hex).base64URL)"}]
        }
        """
        XCTAssertThrowsError(try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: Data(example.utf8)
        )) { XCTAssertEqual($0 as? MacCommercialConfigurationError, .untrusted) }
    }

    func testCheckedInProductionConfigurationMatchesLicenseAuthority() throws {
        let data = try Data(contentsOf: repository.appendingPathComponent(
            "mac/app/commercial-license-config.json"
        ))
        let configuration = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: data
        )

        XCTAssertEqual(configuration.environment, .production)
        XCTAssertEqual(configuration.issuer, "https://commercial.geminihe.org")
        XCTAssertEqual(
            configuration.refreshURL?.absoluteString,
            "https://commercial.geminihe.org/v1/tenants/superconnect/grants/refresh"
        )
        XCTAssertNil(configuration.checkoutURL)
        XCTAssertNil(configuration.serviceEndpoints)
        let key = try XCTUnwrap(configuration.key(id: "commercial-superconnect-production-1"))
        XCTAssertEqual(key.count, 65)
        XCTAssertEqual(key.first, 0x04)
        XCTAssertEqual(
            key.base64URL,
            "BMDUeXxJRgRWAnLKAh348RX-HjozXhc4mALIspf0IkbUMdhGdaK__N4FoxJTekGivL2Ga1ssC4mSZf9FnnwN_WI"
        )
    }

    private func configured(_ vector: Vector) throws -> MacCommercialLicenseConfiguration {
        let publicKey = try Data(strictHex: vector.publicKeySEC1Hex).base64URL
        let document = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"\(vector.issuer)",
          "audience":"\(vector.audience)",
          "refreshUrl":"https://license.superconnect.app/v1/grants/refresh",
          "verificationKeys":[{"kid":"test-key-1","publicKeySEC1Base64URL":"\(publicKey)"}]
        }
        """
        return try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: Data(document.utf8)
        )
    }

    private func loadVector() throws -> Vector {
        try JSONDecoder().decode(Vector.self, from: Data(contentsOf: repository.appendingPathComponent(
            "commercial/test-vectors/sc-license-v1.json"
        )))
    }

    private var repository: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private final class FakeKeyStore: MacCommercialDeviceKeyProviding {
    let identity: MacCommercialDeviceIdentity
    init(identity: MacCommercialDeviceIdentity) { self.identity = identity }
    func loadOrCreate() throws -> MacCommercialDeviceIdentity { identity }
    func sign(_ challenge: Data) throws -> Data { challenge }
}

private final class FakeCache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    var removed = false
    var removeError: Error?
    init(record: MacCommercialCachedGrant?, removeError: Error? = nil) {
        self.record = record
        self.removeError = removeError
    }
    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) { self.record = record }
    func remove() throws {
        if let removeError { throw removeError }
        removed = true
        record = nil
    }
}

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
