import Foundation
import SuperconnectBaselineEntitlement
import XCTest
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialRuntimeClientTests: XCTestCase {
    func testLoginIntentContinuesOnForegroundWithoutReopeningHostedFlow() async throws {
        let worker = ScriptedRuntimeWorker(outcomes: [
            try outcome(
                state: "requires_hosted_flow",
                reason: "purchase_required",
                nextAction: [
                    "type": "open_hosted_url",
                    "url": "https://runtime.example/hosted/login",
                    "expiresAt": 4_000_000_000,
                ]
            ),
            try outcome(
                state: "pending",
                reason: "purchase_required",
                nextAction: ["type": "wait"]
            ),
        ])
        let fixture = try makeFixture(cache: RuntimeClientCache(record: nil))
        var opened = [URL]()
        let client = MacCommercialRuntimeClient(
            configuration: fixture.configuration,
            grantRuntime: fixture.runtime,
            installationID: "install-runtime-client-1",
            worker: worker,
            opener: { url in opened.append(url); return true }
        )

        client.requestRuntimeIntent(.ensureAccess)
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 1 }
        XCTAssertEqual(opened.map(\.absoluteString), ["https://runtime.example/hosted/login"])

        client.applicationDidBecomeActive()
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 2 }

        XCTAssertEqual(worker.commands, [.ensureAccess, .ensureAccess])
        XCTAssertEqual(worker.restartCount, 0)
        XCTAssertEqual(opened.count, 1)
        XCTAssertEqual(fixture.provider.current, .locked)
    }

    func testRestoreThenSignOutRestartsSDKAndDoesNotSetDeletionFence() async throws {
        let worker = ScriptedRuntimeWorker(outcomes: [
            try outcome(
                state: "pending",
                reason: "purchase_required",
                nextAction: ["type": "wait"]
            ),
            try outcome(
                state: "revoked",
                status: "revoked",
                reason: "signed_out",
                nextAction: ["type": "complete"]
            ),
        ])
        let cache = RuntimeClientCache(record: cachedRecord())
        let fixture = try makeFixture(cache: cache)
        let client = MacCommercialRuntimeClient(
            configuration: fixture.configuration,
            grantRuntime: fixture.runtime,
            installationID: "install-runtime-client-1",
            worker: worker,
            opener: { _ in true }
        )

        client.requestRuntimeIntent(.restoreAccess)
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 1 }
        client.requestRuntimeIntent(.signOut)
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 2 }

        XCTAssertEqual(worker.commands, [.restoreAccess, .signOut])
        XCTAssertEqual(worker.restartCount, 1)
        XCTAssertNil(cache.record)
        XCTAssertFalse(fixture.fence.deleted)
        XCTAssertTrue(fixture.fence.revoked)
        XCTAssertEqual(fixture.provider.current, .locked)
    }

    func testExactVersionedDeletionSetsFenceAndClearsGrant() async throws {
        let worker = ScriptedRuntimeWorker(outcomes: [
            try outcome(
                state: "revoked",
                status: "revoked",
                reason: "account_deleted",
                nextAction: ["type": "complete"]
            ),
        ])
        let cache = RuntimeClientCache(record: cachedRecord())
        let fixture = try makeFixture(cache: cache)
        let client = MacCommercialRuntimeClient(
            configuration: fixture.configuration,
            grantRuntime: fixture.runtime,
            installationID: "install-runtime-client-1",
            worker: worker,
            opener: { _ in true }
        )

        client.requestRuntimeIntent(.manageAccount)
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 1 }

        XCTAssertEqual(worker.commands, [.manageAccount])
        XCTAssertTrue(fixture.fence.deleted)
        XCTAssertFalse(fixture.fence.revoked)
        XCTAssertNil(cache.record)
        XCTAssertEqual(fixture.provider.current, .locked)
    }

    func testMalformedDeletionLocksWithoutSettingFence() async throws {
        let worker = ScriptedRuntimeWorker(outcomes: [
            try outcome(
                state: "revoked",
                status: "revoked",
                reason: "account_deleted",
                capabilities: ["screen_cast"],
                nextAction: ["type": "complete"]
            ),
        ])
        let cache = RuntimeClientCache(record: cachedRecord())
        let fixture = try makeFixture(cache: cache)
        let client = MacCommercialRuntimeClient(
            configuration: fixture.configuration,
            grantRuntime: fixture.runtime,
            installationID: "install-runtime-client-1",
            worker: worker,
            opener: { _ in true }
        )

        client.requestRuntimeIntent(.manageAccount)
        await eventually { client.canRequestRuntimeIntent && worker.commands.count == 1 }

        XCTAssertFalse(fixture.fence.deleted)
        XCTAssertTrue(fixture.fence.revoked)
        XCTAssertNil(cache.record)
        XCTAssertEqual(fixture.provider.current, .locked)
    }

    func testSignOutAndRevocationFenceBlockRestartWhenCacheRemovalFails() async throws {
        let cases: [(reason: String, state: String, status: String, intent: MacCommercialRuntimeIntent)] = [
            ("signed_out", "locked", "locked", .signOut),
            ("access_revoked", "revoked", "revoked", .ensureAccess),
        ]
        for item in cases {
            let worker = ScriptedRuntimeWorker(outcomes: [
                try outcome(
                    state: item.state,
                    status: item.status,
                    reason: item.reason,
                    nextAction: ["type": "complete"]
                ),
            ])
            let cache = RuntimeClientCache(
                record: cachedRecord(),
                removeError: MacCommercialGrantCacheError.invalid
            )
            let fixture = try makeFixture(cache: cache)
            let client = MacCommercialRuntimeClient(
                configuration: fixture.configuration,
                grantRuntime: fixture.runtime,
                installationID: "install-runtime-client-1",
                worker: worker,
                opener: { _ in true }
            )

            client.requestRuntimeIntent(item.intent)
            await eventually { client.canRequestRuntimeIntent && worker.commands.count == 1 }

            XCTAssertTrue(fixture.fence.revoked, item.reason)
            XCTAssertFalse(fixture.fence.deleted, item.reason)
            XCTAssertNotNil(cache.record, item.reason)
            XCTAssertEqual(fixture.provider.current, .locked, item.reason)

            let restartedProvider = StandardEntitlementProvider(.allDevice)
            let restarted = try MacCommercialAccessRuntime(
                provider: restartedProvider,
                configuration: try licenseConfiguration(),
                keyStore: RuntimeClientKeyStore(),
                cache: cache,
                fence: fixture.fence
            )
            XCTAssertThrowsError(try restarted.restoreCachedGrant()) {
                XCTAssertEqual($0 as? MacCommercialAccessError, .revoked, item.reason)
            }
            XCTAssertEqual(restartedProvider.current, .locked, item.reason)
        }
    }

    #if SC_COMMERCIAL_RUNTIME_SDK
    func testSelectedSDKOwnsProofMessageAndRejectsWrongAudience() throws {
        let challenge: [String: Any] = [
            "id": "challenge_mac_runtime_1",
            "operation": "enroll",
            "audience": "com.superconnect.mac",
            "nonce": Array(repeating: 7, count: 32),
            "expires_at_unix_seconds": 4_000_000_000 as UInt64,
        ]
        let payload = try JSONSerialization.data(withJSONObject: challenge).scBase64URL
        var publicKey = Data(repeating: 1, count: 65)
        publicKey[0] = 0x04

        let message = try MacCommercialRuntimeNativeWorker.signingMessage(
            payloadBase64URL: payload,
            expectedAudience: "com.superconnect.mac",
            publicKeySEC1: publicKey
        )
        XCTAssertTrue(message.starts(with: Data("SC-DEVICE-PROOF-v1\0".utf8)))
        XCTAssertEqual(Data(message.suffix(publicKey.count)), publicKey)

        XCTAssertThrowsError(try MacCommercialRuntimeNativeWorker.signingMessage(
            payloadBase64URL: payload,
            expectedAudience: "com.superconnect.receiver",
            publicKeySEC1: publicKey
        ))
    }
    #endif

    private func makeFixture(
        cache: RuntimeClientCache
    ) throws -> (
        configuration: MacCommercialRuntimeConfiguration,
        runtime: MacCommercialAccessRuntime,
        provider: StandardEntitlementProvider,
        fence: RuntimeClientDeletionFence
    ) {
        let provider = StandardEntitlementProvider(.allDevice)
        let fence = RuntimeClientDeletionFence()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try licenseConfiguration(),
            keyStore: RuntimeClientKeyStore(),
            cache: cache,
            fence: fence
        )
        return (try runtimeConfiguration(), runtime, provider, fence)
    }

    private func runtimeConfiguration() throws -> MacCommercialRuntimeConfiguration {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-runtime-client-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("runtime.json")
        try Data("""
        {
          "contract":"COMMERCIAL-SDK-C-v1",
          "serviceOrigin":"https://runtime.example",
          "applicationId":"superconnect",
          "clientTargetId":"superconnect.macos.direct",
          "environment":"sandbox",
          "sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"macos"},
          "trustedHostedFlowOrigins":["https://runtime.example"]
        }
        """.utf8).write(to: file, options: .atomic)
        guard case let .configured(configuration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": file.path]
        ) else {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        return configuration
    }

    private func licenseConfiguration() throws -> MacCommercialLicenseConfiguration {
        try JSONDecoder().decode(MacCommercialLicenseConfiguration.self, from: Data("""
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"https://license.runtime.test",
          "audience":"com.superconnect.mac",
          "refreshUrl":"https://license.runtime.test/v1/grants/refresh",
          "verificationKeys":[{
            "kid":"runtime-test-key",
            "publicKeySEC1Base64URL":"BDrasV1mJWvxXNcWA1s_BBRE5RL-0d1k1Lp1WX0g42bxVG0skKg-uroBWVCZ5fP_u9M4THSU3mdZ_dXmXvrpzGc"
          }]
        }
        """.utf8))
    }

    private func outcome(
        state: String,
        status: String = "locked",
        reason: String,
        capabilities: [String] = [],
        nextAction: [String: Any]
    ) throws -> MacCommercialRuntimeOutcome {
        let access: [String: Any] = [
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.macos.direct",
            "status": status,
            "capabilities": capabilities,
            "issuedAt": 2_300_000_000 as UInt64,
            "validUntil": NSNull(),
            "offlineUntil": NSNull(),
            "entitlementVersion": 0,
            "policyRevision": 0,
            "safeReasonCode": reason,
            "deviceId": NSNull(),
            "licenseEnvelope": NSNull(),
        ]
        return try JSONDecoder().decode(
            MacCommercialRuntimeOutcome.self,
            from: JSONSerialization.data(withJSONObject: [
                "contract": "COMMERCIAL-SDK-C-OUTCOME-v1",
                "runtimeSessionId": "rts_mac_runtime_client_1",
                "sessionVersion": 3,
                "state": state,
                "access": access,
                "nextAction": nextAction,
            ])
        )
    }

    private func cachedRecord() -> MacCommercialCachedGrant {
        MacCommercialCachedGrant(
            token: Data("cached.invalid.token".utf8),
            deviceThumbprintSHA256: Data(repeating: 0x11, count: 32),
            lastTrustedServerUnixSeconds: 2_300_000_000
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

private final class ScriptedRuntimeWorker: MacCommercialRuntimeWorking, @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: [MacCommercialRuntimeOutcome]
    private var recordedCommands = [MacCommercialRuntimeCommand]()
    private var recordedRestarts = 0

    init(outcomes: [MacCommercialRuntimeOutcome]) { remaining = outcomes }

    func restart() {
        lock.lock()
        recordedRestarts += 1
        lock.unlock()
    }

    func advance(command: MacCommercialRuntimeCommand) throws -> MacCommercialRuntimeOutcome {
        lock.lock()
        defer { lock.unlock() }
        recordedCommands.append(command)
        guard !remaining.isEmpty else { throw MacCommercialRuntimeError.invalidOutcome }
        return remaining.removeFirst()
    }

    var commands: [MacCommercialRuntimeCommand] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCommands
    }

    var restartCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recordedRestarts
    }
}

private final class RuntimeClientCache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    var removeError: Error?
    init(record: MacCommercialCachedGrant?, removeError: Error? = nil) {
        self.record = record
        self.removeError = removeError
    }
    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) { self.record = record }
    func remove() throws {
        if let removeError { throw removeError }
        record = nil
    }
}

private final class RuntimeClientDeletionFence: MacCommercialAccessFencing {
    var deleted = false
    var revoked = false
    func isDeletionSet() -> Bool { deleted }
    func setDeletion() { deleted = true }
    func clearDeletion() { deleted = false }
    func isRevocationSet() -> Bool { revoked }
    func setRevocation() { revoked = true }
    func clearRevocation() { revoked = false }
}

private final class RuntimeClientKeyStore: MacCommercialDeviceKeyProviding {
    private let identity = MacCommercialDeviceIdentity(
        publicKeySEC1: Data([0x04]) + Data(repeating: 0x11, count: 64),
        thumbprintSHA256: Data(repeating: 0x11, count: 32)
    )
    func loadOrCreate() -> MacCommercialDeviceIdentity { identity }
    func sign(_ challenge: Data) -> Data { challenge }
}
