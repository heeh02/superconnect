import Foundation
import XCTest
@testable import SuperconnectMacCommercial

final class MacCommercialRuntimeTests: XCTestCase {
    func testRuntimeIntentCodesAndForegroundCommandSelectionMatchCAbi() {
        XCTAssertEqual(MacCommercialRuntimeIntent.ensureAccess.commandCode, 1)
        XCTAssertEqual(MacCommercialRuntimeIntent.manageAccount.commandCode, 2)
        XCTAssertEqual(MacCommercialRuntimeIntent.restoreAccess.commandCode, 3)
        XCTAssertEqual(MacCommercialRuntimeIntent.signOut.commandCode, 4)
        XCTAssertEqual(
            MacCommercialRuntimeIntent.foregroundIntent(after: nil),
            .ensureAccess
        )
        XCTAssertEqual(
            MacCommercialRuntimeIntent.foregroundIntent(after: .manageAccount),
            .manageAccount
        )
        XCTAssertEqual(
            MacCommercialRuntimeIntent.foregroundIntent(after: .signOut),
            .signOut
        )
    }

    func testBundleFallbackAndConfigurationPriority() throws {
        let supportDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("superconnect-runtime-priority-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: supportDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: supportDirectory) }
        let supportURL = supportDirectory.appendingPathComponent("commercial-runtime-config.json")

        guard case let .configured(bundleConfiguration) = MacCommercialRuntimeConfiguration.load(
            environment: [:],
            bundle: .module,
            applicationSupportURL: supportURL
        ) else {
            return XCTFail("bundle runtime config should be selected when user config is absent")
        }
        XCTAssertEqual(bundleConfiguration.serviceOrigin, "https://bundle-runtime.example")

        try Data(runtimeConfig(origin: "https://app-support-runtime.example").utf8)
            .write(to: supportURL, options: .atomic)
        guard case let .configured(appSupportConfiguration) = MacCommercialRuntimeConfiguration.load(
            environment: [:],
            bundle: .module,
            applicationSupportURL: supportURL
        ) else {
            return XCTFail("AppSupport runtime config should outrank the bundle")
        }
        XCTAssertEqual(appSupportConfiguration.serviceOrigin, "https://app-support-runtime.example")

        let explicitURL = supportDirectory.appendingPathComponent("explicit.json")
        try Data(runtimeConfig(origin: "https://explicit-runtime.example").utf8)
            .write(to: explicitURL, options: .atomic)
        guard case let .configured(explicitConfiguration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": explicitURL.path],
            bundle: .module,
            applicationSupportURL: supportURL
        ) else {
            return XCTFail("explicit runtime config should outrank AppSupport")
        }
        XCTAssertEqual(explicitConfiguration.serviceOrigin, "https://explicit-runtime.example")
    }

    func testInvalidBundleRuntimeConfigDoesNotFallback() throws {
        let supportURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("missing-support-\(UUID().uuidString)/commercial-runtime-config.json")
        let bundleRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("superconnect-invalid-runtime-\(UUID().uuidString).bundle")
        let contents = bundleRoot.appendingPathComponent("Contents")
        let resources = contents.appendingPathComponent("Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bundleRoot) }
        let info: [String: String] = [
            "CFBundleIdentifier": "com.superconnect.invalid-runtime-fixture",
            "CFBundleName": "InvalidRuntimeFixture",
        ]
        try JSONSerialization.data(withJSONObject: info).write(
            to: contents.appendingPathComponent("Info.plist"),
            options: .atomic
        )
        try Data("{\"contract\":\"wrong\"}".utf8).write(
            to: resources.appendingPathComponent("commercial-runtime-config.json"),
            options: .atomic
        )
        let bundle = try XCTUnwrap(Bundle(url: bundleRoot))

        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: [:],
                bundle: bundle,
                applicationSupportURL: supportURL
            ),
            .malformed
        )
    }

    func testOperatorConfigurationIsExplicitAndNativeOwnsDeviceIdentity() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("superconnect-runtime-config-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("commercial-runtime-config.json")
        let valid = """
        {
          "contract":"COMMERCIAL-SDK-C-v1",
          "serviceOrigin":"https://commercial.geminihe.org",
          "applicationId":"superconnect",
          "clientTargetId":"superconnect.macos.direct",
          "environment":"production",
          "sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"macos"},
          "trustedHostedFlowOrigins":["https://commercial.geminihe.org"]
        }
        """
        try Data(valid.utf8).write(to: path, options: .atomic)

        guard case let .configured(configuration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
        ) else {
            return XCTFail("operator config should be accepted")
        }
        XCTAssertEqual(configuration.clientTargetID, "superconnect.macos.direct")
        XCTAssertEqual(configuration.sdkVersion, "1.1.0")
        XCTAssertTrue(configuration.supportsExplicitAccountDeletion)
        XCTAssertEqual(configuration.trustedHostedFlowOrigins.count, 1)
        XCTAssertTrue(configuration.trusts(URL(
            string: "https://commercial.geminihe.org/hosted/flows/flow_1?return=1"
        )!))
        XCTAssertFalse(configuration.trusts(URL(
            string: "https://evil.example/hosted/flows/flow_1?return=1"
        )!))

        let withDevice = valid.replacingOccurrences(
            of: "\"trustedHostedFlowOrigins\"",
            with: "\"device\":{\"installationId\":\"operator-must-not-supply\",\"publicKeyThumbprint\":\"bad\"},\"trustedHostedFlowOrigins\""
        )
        try Data(withDevice.utf8).write(to: path, options: .atomic)
        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
            ),
            .malformed
        )

        for invalid in [
            valid.replacingOccurrences(of: "https://commercial.geminihe.org", with: "https://other.example"),
            valid.replacingOccurrences(of: "\"version\":\"1.1.0\"", with: "\"version\":\"1.0.0\""),
            valid.replacingOccurrences(of: "\"platform\":\"macos\"", with: "\"platform\":\"windows\""),
        ] {
            try Data(invalid.utf8).write(to: path, options: .atomic)
            XCTAssertEqual(
                MacCommercialRuntimeConfiguration.load(
                    environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
                ),
                .malformed
            )
        }
    }

    func testMissingAndMalformedOperatorConfigurationRemainDistinct() throws {
        let absent = MacCommercialRuntimeConfiguration.load(
            environment: [
                "SC_MAC_COMMERCIAL_RUNTIME_CONFIG": FileManager.default.temporaryDirectory
                    .appendingPathComponent("does-not-exist-\(UUID().uuidString)").path
            ]
        )
        XCTAssertEqual(absent, .absent)

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("superconnect-runtime-malformed-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("config.json")
        try Data("not-json".utf8).write(to: path, options: .atomic)
        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
            ),
            .malformed
        )
    }

    func testActiveOutcomeWithoutLicenseOrExpectedCapabilityCannotAuthorize() throws {
        let outcome = try decodeOutcome(
            capabilities: ["remote_control"],
            licenseEnvelope: nil,
            deviceID: "install-opaque-1"
        )
        XCTAssertFalse(outcome.isAuthorized(for: "install-opaque-1"))

        let noLicense = try decodeOutcome(
            capabilities: ["screen_cast"],
            licenseEnvelope: nil,
            deviceID: "install-opaque-1"
        )
        XCTAssertFalse(noLicense.isAuthorized(for: "install-opaque-1"))

        let authorizedShape = try decodeOutcome(
            capabilities: ["screen_cast"],
            licenseEnvelope: "three.segment.token",
            deviceID: "install-opaque-1"
        )
        XCTAssertTrue(authorizedShape.isAuthorized(for: "install-opaque-1"))
    }

    func testMalformedOutcomeContractIsRejected() {
        let malformed = """
        {"contract":"wrong","runtimeSessionId":"rts_1","sessionVersion":1,
         "state":"active","access":{},"nextAction":{"type":"complete"}}
        """
        XCTAssertThrowsError(
            try JSONDecoder().decode(
                MacCommercialRuntimeOutcome.self,
                from: Data(malformed.utf8)
            )
        )
    }

    func testOnlyVersionedManageAccountTerminalTupleCompletesDeletion() throws {
        let deleted = try decodeRevokedOutcome(reason: "account_deleted")
        XCTAssertTrue(deleted.isExplicitAccountDeletionCompletion(
            command: .manageAccount,
            sdkVersion: "1.1.0"
        ))
        XCTAssertFalse(deleted.isExplicitAccountDeletionCompletion(
            command: .ensureAccess,
            sdkVersion: "1.1.0"
        ))
        XCTAssertFalse(deleted.isExplicitAccountDeletionCompletion(
            command: .manageAccount,
            sdkVersion: "1.0.0"
        ))

        let refund = try decodeRevokedOutcome(reason: "access_revoked")
        XCTAssertFalse(refund.isExplicitAccountDeletionCompletion(
            command: .manageAccount,
            sdkVersion: "1.1.0"
        ))
        let signedOut = try decodeRevokedOutcome(reason: "signed_out")
        XCTAssertFalse(signedOut.isExplicitAccountDeletionCompletion(
            command: .signOut,
            sdkVersion: "1.1.0"
        ))
        let retainedAuthorization = try decodeRevokedOutcome(
            reason: "account_deleted",
            capabilities: ["screen_cast"],
            licenseEnvelope: "stale.token.value"
        )
        XCTAssertFalse(retainedAuthorization.isExplicitAccountDeletionCompletion(
            command: .manageAccount,
            sdkVersion: "1.1.0"
        ))
    }

    func testForegroundHostedFlowDoesNotReopenTheSameBrowserURL() {
        var gate = MacCommercialRuntimeHostedFlowGate()
        var opens = 0
        let url = URL(string: "https://license.superconnect.geminihe.org/flow/1")!
        XCTAssertTrue(gate.openIfNeeded(sessionID: "rts_1", url: url) {
            opens += 1
            return true
        })
        XCTAssertFalse(gate.openIfNeeded(sessionID: "rts_1", url: url) {
            opens += 1
            return true
        })
        XCTAssertEqual(opens, 1)
    }

    func testExplicitHostedFlowRecordsForAutomaticForeground() {
        var gate = MacCommercialRuntimeHostedFlowGate()
        var opens = 0
        let url = URL(string: "https://license-superconnect.geminihe.org/flow/1")!
        XCTAssertTrue(gate.openIfNeeded(sessionID: "rts_1", url: url, force: true) {
            opens += 1
            return true
        })
        XCTAssertFalse(gate.openIfNeeded(sessionID: "rts_1", url: url) {
            opens += 1
            return true
        })
        XCTAssertTrue(gate.openIfNeeded(sessionID: "rts_1", url: url, force: true) {
            opens += 1
            return true
        })
        XCTAssertFalse(gate.openIfNeeded(sessionID: "rts_1", url: url) {
            opens += 1
            return true
        })
        XCTAssertEqual(opens, 2)
    }

    private func decodeOutcome(
        capabilities: [String],
        licenseEnvelope: String?,
        deviceID: String
    ) throws -> MacCommercialRuntimeOutcome {
        var access: [String: Any] = [
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.macos.direct",
            "status": "active",
            "capabilities": capabilities,
            "issuedAt": 2_300_000_000,
            "validUntil": 2_300_003_600,
            "offlineUntil": 2_300_007_200,
            "entitlementVersion": 3,
            "policyRevision": 7,
            "deviceId": deviceID,
        ]
        access["licenseEnvelope"] = licenseEnvelope ?? NSNull()
        let object: [String: Any] = [
            "contract": "COMMERCIAL-SDK-C-OUTCOME-v1",
            "runtimeSessionId": "rts_1",
            "sessionVersion": 1,
            "state": "active",
            "access": access,
            "nextAction": ["type": "complete"],
        ]
        let data = try JSONSerialization.data(withJSONObject: object)
        return try JSONDecoder().decode(MacCommercialRuntimeOutcome.self, from: data)
    }

    private func decodeRevokedOutcome(
        reason: String,
        capabilities: [String] = [],
        licenseEnvelope: String? = nil
    ) throws -> MacCommercialRuntimeOutcome {
        var access: [String: Any] = [
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.macos.direct",
            "status": "revoked",
            "capabilities": capabilities,
            "issuedAt": 2_300_000_000,
            "validUntil": NSNull(),
            "offlineUntil": NSNull(),
            "entitlementVersion": 0,
            "policyRevision": 0,
            "safeReasonCode": reason,
            "deviceId": NSNull(),
        ]
        access["licenseEnvelope"] = licenseEnvelope ?? NSNull()
        let object: [String: Any] = [
            "contract": "COMMERCIAL-SDK-C-OUTCOME-v1",
            "runtimeSessionId": "rts_deleted_1",
            "sessionVersion": 3,
            "state": "revoked",
            "access": access,
            "nextAction": ["type": "complete"],
        ]
        return try JSONDecoder().decode(
            MacCommercialRuntimeOutcome.self,
            from: JSONSerialization.data(withJSONObject: object)
        )
    }

    private func runtimeConfig(origin: String) -> String {
        """
        {
          "contract":"COMMERCIAL-SDK-C-v1",
          "serviceOrigin":"\(origin)",
          "applicationId":"superconnect",
          "clientTargetId":"superconnect.macos.direct",
          "environment":"sandbox",
          "sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"macos"},
          "trustedHostedFlowOrigins":["\(origin)"]
        }
        """
    }
}
