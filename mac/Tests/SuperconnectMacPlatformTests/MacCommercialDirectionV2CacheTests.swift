import Foundation
import SuperconnectBaselineEntitlement
import XCTest
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialDirectionV2CacheTests: XCTestCase {
    func testSDK13CacheIsReverifiedWithWallAndTrustedServerTime() async throws {
        let configuration = try loadRuntimeConfiguration()
        let verified = try decodedVerifiedLicense()
        let thumbprint = Data(repeating: 0x42, count: 32)
        let cache = DirectionV2Cache(record: MacCommercialCachedGrant(
            token: Data("cached.v2.token".utf8),
            deviceThumbprintSHA256: thumbprint,
            lastTrustedServerUnixSeconds: 2_300_000_100
        ))
        let provider = StandardEntitlementProvider()
        let runtime = try makeRuntime(provider: provider, cache: cache, thumbprint: thumbprint)
        XCTAssertTrue(runtime.acceptsRuntimeEnvironment("sandbox"))
        XCTAssertFalse(runtime.acceptsRuntimeEnvironment("production"))
        let worker = DirectionV2Worker(verified: verified)
        let client = MacCommercialRuntimeClient(
            configuration: configuration,
            grantRuntime: runtime,
            installationID: "installation-macos-v2",
            worker: worker,
            opener: { _ in true },
            now: { Date(timeIntervalSince1970: 2_300_000_000) }
        )

        client.restoreCachedAccess()
        await eventually {
            client.canRequestRuntimeIntent
                && provider.current.effectiveDirectionCapabilities == [.macOSToAndroid]
        }

        XCTAssertEqual(worker.verificationCalls.count, 1)
        XCTAssertEqual(worker.verificationCalls.first?.wallClock, 2_300_000_000)
        XCTAssertEqual(worker.verificationCalls.first?.lastTrustedServerTime, 2_300_000_100)
        XCTAssertTrue(provider.current.sourceRoleAuthorized)
        XCTAssertFalse(provider.current.receiverRoleAuthorized)
    }

    func testSDK13CacheVerificationFailureAndDeviceMismatchStayLocked() async throws {
        let configuration = try loadRuntimeConfiguration()
        let thumbprint = Data(repeating: 0x42, count: 32)

        for (label, cacheThumbprint, workerError) in [
            ("sdk-verification", thumbprint, MacCommercialRuntimeError.invalidOutcome),
            ("device-mismatch", Data(repeating: 0x43, count: 32), nil),
        ] {
            let cache = DirectionV2Cache(record: MacCommercialCachedGrant(
                token: Data("cached.v2.token".utf8),
                deviceThumbprintSHA256: cacheThumbprint,
                lastTrustedServerUnixSeconds: 2_300_000_100
            ))
            let provider = StandardEntitlementProvider(.allDevice)
            let fence = DirectionV2Fence()
            let runtime = try makeRuntime(
                provider: provider,
                cache: cache,
                thumbprint: thumbprint,
                fence: fence
            )
            let worker = DirectionV2Worker(error: workerError)
            let client = MacCommercialRuntimeClient(
                configuration: configuration,
                grantRuntime: runtime,
                installationID: "installation-macos-v2",
                worker: worker,
                opener: { _ in true },
                now: { Date(timeIntervalSince1970: 2_300_000_000) }
            )

            client.restoreCachedAccess()
            await eventually { client.canRequestRuntimeIntent && provider.current == .locked }
            if label == "device-mismatch" {
                XCTAssertTrue(cache.removed, label)
                XCTAssertTrue(worker.verificationCalls.isEmpty, label)
            } else {
                XCTAssertEqual(worker.verificationCalls.count, 1, label)
                XCTAssertTrue(cache.removed, label)
                XCTAssertTrue(fence.revoked, label)
            }
        }
    }

    func testSDK13OnlineOutcomeProjectsOnlyVerifiedEffectiveDirection() async throws {
        let configuration = try loadRuntimeConfiguration()
        let outcome = try decodedOutcome(
            accessCapabilities: [CommercialDirectionCapability.macOSToAndroid.rawValue],
            verified: verifiedLicenseObject()
        )
        let thumbprint = Data(repeating: 0x42, count: 32)
        let cache = DirectionV2Cache(record: nil)
        let provider = StandardEntitlementProvider()
        let runtime = try makeRuntime(provider: provider, cache: cache, thumbprint: thumbprint)
        let client = MacCommercialRuntimeClient(
            configuration: configuration,
            grantRuntime: runtime,
            installationID: "installation-macos-v2",
            worker: DirectionV2Worker(outcome: outcome),
            opener: { _ in true }
        )

        client.requestRuntimeIntent(.ensureAccess)
        await eventually {
            client.canRequestRuntimeIntent
                && provider.current.effectiveDirectionCapabilities == [.macOSToAndroid]
        }

        XCTAssertEqual(cache.record?.token, Data("header.payload.signature".utf8))
        XCTAssertEqual(provider.current.commercialGrant, .supporter)
        XCTAssertTrue(provider.current.sourceRoleAuthorized)
    }

    func testSDK13GenericActiveOutcomeCannotPopulateCacheOrAccess() async throws {
        let configuration = try loadRuntimeConfiguration()
        let outcome = try decodedOutcome(accessCapabilities: ["screen_cast"], verified: nil)
        let thumbprint = Data(repeating: 0x42, count: 32)
        let cache = DirectionV2Cache(record: MacCommercialCachedGrant(
            token: Data("older.cached.v2".utf8),
            deviceThumbprintSHA256: thumbprint,
            lastTrustedServerUnixSeconds: 2_300_000_000
        ))
        let provider = StandardEntitlementProvider(.allDevice)
        let fence = DirectionV2Fence()
        let runtime = try makeRuntime(
            provider: provider,
            cache: cache,
            thumbprint: thumbprint,
            fence: fence
        )
        let client = MacCommercialRuntimeClient(
            configuration: configuration,
            grantRuntime: runtime,
            installationID: "installation-macos-v2",
            worker: DirectionV2Worker(outcome: outcome),
            opener: { _ in true }
        )

        client.requestRuntimeIntent(.ensureAccess)
        await eventually { client.canRequestRuntimeIntent && provider.current == .locked }

        XCTAssertNil(cache.record)
        XCTAssertTrue(cache.removed)
        XCTAssertTrue(fence.revoked)
    }

    private func makeRuntime(
        provider: StandardEntitlementProvider,
        cache: DirectionV2Cache,
        thumbprint: Data,
        fence: DirectionV2Fence = DirectionV2Fence()
    ) throws -> MacCommercialAccessRuntime {
        try MacCommercialAccessRuntime(
            provider: provider,
            configuration: licenseConfiguration(),
            keyStore: DirectionV2KeyStore(thumbprint: thumbprint),
            cache: cache,
            fence: fence
        )
    }

    private func loadRuntimeConfiguration() throws -> MacCommercialRuntimeConfiguration {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-direction-cache-v2-\(UUID().uuidString).json")
        try Data(v2Configuration.utf8).write(to: path, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        guard case let .configured(configuration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
        ) else { throw MacCommercialRuntimeError.invalidConfiguration }
        return configuration
    }

    private func licenseConfiguration() throws -> MacCommercialLicenseConfiguration {
        try JSONDecoder().decode(MacCommercialLicenseConfiguration.self, from: Data("""
        {"contract":"superconnect.mac-commercial-license-config.v1","environment":"STAGING",
         "issuer":"https://sandbox-commercial.geminihe.org","audience":"com.superconnect.mac",
         "refreshUrl":"https://sandbox-commercial.geminihe.org/v1/grants/refresh",
         "verificationKeys":[{"kid":"commercial-superconnect-sandbox-1",
         "publicKeySEC1Base64URL":"BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk"}]}
        """.utf8))
    }

    private var v2Configuration: String {
        """
        {"contract":"COMMERCIAL-SDK-C-v1","serviceOrigin":"https://sandbox-commercial.geminihe.org",
         "applicationId":"superconnect","clientTargetId":"superconnect.macos.direct","environment":"sandbox",
         "sdk":{"name":"commercial-sdk-c","version":"1.3.0","platform":"macos"},
         "trustedHostedFlowOrigins":["https://sandbox-commercial.geminihe.org"],
         "licenseV2Trust":{"tokenType":"SC-LICENSE-v2","issuer":"https://sandbox-commercial.geminihe.org",
         "audience":"com.superconnect.mac","policyRevision":2,"verificationKeys":[{
         "keyId":"commercial-superconnect-sandbox-1",
         "publicKeySec1Base64Url":"BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk",
         "verifyFrom":1,"verifyUntil":4102444800}]}}
        """
    }

    private func decodedVerifiedLicense() throws -> MacCommercialVerifiedLicenseV2 {
        try JSONDecoder().decode(
            MacCommercialVerifiedLicenseV2.self,
            from: JSONSerialization.data(withJSONObject: verifiedLicenseObject())
        )
    }

    private func verifiedLicenseObject() -> [String: Any] {
        let direction = CommercialDirectionCapability.macOSToAndroid.rawValue
        return [
            "contract": "SC-LICENSE-V2-VERIFIED-C-v1",
            "grant": "supporter",
            "entitledCapabilities": [direction],
            "capabilities": [direction],
            "unavailableCapabilities": [],
            "policyRevision": 2,
            "availabilityRevision": 7,
            "entitlementVersion": 11,
            "issuedAt": 2_300_000_000,
            "validUntil": 2_300_003_600,
            "offlineUntil": 2_300_007_200,
            "validity": "online",
        ]
    }

    private func decodedOutcome(
        accessCapabilities: [String],
        verified: [String: Any]?
    ) throws -> MacCommercialRuntimeOutcome {
        var object: [String: Any] = [
            "contract": "COMMERCIAL-SDK-C-OUTCOME-v1",
            "runtimeSessionId": "rts_direction_v2",
            "sessionVersion": 4,
            "state": "active",
            "access": [
                "applicationId": "superconnect",
                "clientTargetId": "superconnect.macos.direct",
                "status": "active",
                "capabilities": accessCapabilities,
                "issuedAt": 2_300_000_000,
                "validUntil": 2_300_003_600,
                "offlineUntil": 2_300_007_200,
                "entitlementVersion": 11,
                "policyRevision": 2,
                "safeReasonCode": NSNull(),
                "deviceId": "installation-macos-v2",
                "licenseEnvelope": "header.payload.signature",
            ],
            "nextAction": ["type": "complete"],
        ]
        if let verified { object["verifiedLicenseV2"] = verified }
        return try JSONDecoder().decode(
            MacCommercialRuntimeOutcome.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private func eventually(
        _ predicate: @escaping @MainActor () -> Bool,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        for _ in 0..<200 {
            if predicate() { return }
            await Task.yield()
        }
        XCTFail("condition was not reached", file: file, line: line)
    }
}

private final class DirectionV2Worker: MacCommercialRuntimeWorking, @unchecked Sendable {
    struct Call: Equatable {
        let wallClock: UInt64
        let lastTrustedServerTime: UInt64
    }
    private let lock = NSLock()
    private let verified: MacCommercialVerifiedLicenseV2?
    private let outcome: MacCommercialRuntimeOutcome?
    private let error: Error?
    private var calls = [Call]()

    init(
        verified: MacCommercialVerifiedLicenseV2? = nil,
        outcome: MacCommercialRuntimeOutcome? = nil,
        error: Error? = nil
    ) {
        self.verified = verified
        self.outcome = outcome
        self.error = error
    }
    func restart() {}
    func advance(command _: MacCommercialRuntimeCommand) throws -> MacCommercialRuntimeOutcome {
        if let error { throw error }
        guard let outcome else { throw MacCommercialRuntimeError.invalidOutcome }
        return outcome
    }
    func verifyCachedLicenseV2(
        token _: Data,
        wallClockUnixSeconds: UInt64,
        lastTrustedServerUnixSeconds: UInt64
    ) throws -> MacCommercialVerifiedLicenseV2 {
        lock.lock()
        calls.append(.init(
            wallClock: wallClockUnixSeconds,
            lastTrustedServerTime: lastTrustedServerUnixSeconds
        ))
        lock.unlock()
        if let error { throw error }
        guard let verified else { throw MacCommercialRuntimeError.invalidOutcome }
        return verified
    }
    var verificationCalls: [Call] {
        lock.lock()
        defer { lock.unlock() }
        return calls
    }
}

private final class DirectionV2Cache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    var removed = false
    init(record: MacCommercialCachedGrant?) { self.record = record }
    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) { self.record = record }
    func remove() {
        removed = true
        record = nil
    }
}

private final class DirectionV2Fence: MacCommercialAccessFencing {
    var deleted = false
    var revoked = false
    func isDeletionSet() -> Bool { deleted }
    func setDeletion() { deleted = true }
    func clearDeletion() { deleted = false }
    func isRevocationSet() -> Bool { revoked }
    func setRevocation() { revoked = true }
    func clearRevocation() { revoked = false }
}

private final class DirectionV2KeyStore: MacCommercialDeviceKeyProviding {
    let identity: MacCommercialDeviceIdentity
    init(thumbprint: Data) {
        identity = MacCommercialDeviceIdentity(
            publicKeySEC1: Data([0x04]) + Data(repeating: 0x22, count: 64),
            thumbprintSHA256: thumbprint
        )
    }
    func loadOrCreate() -> MacCommercialDeviceIdentity { identity }
    func sign(_ challenge: Data) -> Data { challenge }
}
