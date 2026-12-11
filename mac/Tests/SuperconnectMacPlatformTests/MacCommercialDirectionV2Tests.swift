import Foundation
import SuperconnectBaselineEntitlement
import XCTest
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialDirectionV2Tests: XCTestCase {
    func testSDK13StaticTrustIsRequiredAndNativeDeviceIsInjected() throws {
        let configuration = try loadRuntimeConfiguration(v2Configuration())

        XCTAssertEqual(configuration.sdkVersion, "1.3.0")
        XCTAssertTrue(configuration.supportsDirectionLicenseV2)
        XCTAssertTrue(configuration.supportsExplicitAccountDeletion)

        let runtimeJSON = try configuration.sdkJSON(
            installationID: "installation-macos-v2-000000000000000000000000",
            publicKeyThumbprint: String(repeating: "E", count: 43)
        )
        let object = try XCTUnwrap(
            JSONSerialization.jsonObject(with: runtimeJSON) as? [String: Any]
        )
        let device = try XCTUnwrap(object["device"] as? [String: String])
        XCTAssertEqual(
            device["installationId"],
            "installation-macos-v2-000000000000000000000000"
        )
        XCTAssertEqual(device["publicKeyThumbprint"], String(repeating: "E", count: 43))
        let trust = try XCTUnwrap(object["licenseV2Trust"] as? [String: Any])
        XCTAssertEqual(trust["tokenType"] as? String, "SC-LICENSE-v2")
        XCTAssertEqual(trust["audience"] as? String, "com.superconnect.mac")
        XCTAssertEqual(trust["policyRevision"] as? Int, 2)

        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": try write(
                    v2Configuration().replacingOccurrences(
                        of: ",\n  \"licenseV2Trust\":{",
                        with: ",\n  \"removedLicenseV2Trust\":{"
                    )
                ).path]
            ),
            .malformed
        )
        for malformed in [
            v2Configuration().replacingOccurrences(
                of: "\"audience\":\"com.superconnect.mac\"",
                with: "\"audience\":\"com.superconnect.receiver\""
            ),
            v2Configuration().replacingOccurrences(
                of: "\"policyRevision\":2",
                with: "\"policyRevision\":1"
            ),
            v2Configuration().replacingOccurrences(
                of: "\"policyRevision\":2,",
                with: "\"unexpected\":true,\"policyRevision\":2,"
            ),
            v2Configuration().replacingOccurrences(
                of: "\"verifyFrom\":1",
                with: "\"verifyFrom\":0"
            ),
            v2Configuration().replacingOccurrences(
                of: "\"verifyFrom\":1",
                with: "\"verifyFrom\":2"
            ),
            v2Configuration().replacingOccurrences(
                of: "\"verifyUntil\":4102444800",
                with: "\"verifyUntil\":4102444799"
            ),
            v2Configuration().replacingOccurrences(
                of: "\"verifyUntil\":4102444800",
                with: "\"verifyUntil\":4102444801"
            ),
        ] {
            XCTAssertEqual(
                MacCommercialRuntimeConfiguration.load(
                    environment: [
                        "SC_MAC_COMMERCIAL_RUNTIME_CONFIG": try write(malformed).path,
                    ]
                ),
                .malformed
            )
        }
        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": try write(
                    v2Configuration().replacingOccurrences(
                        of: "https://sandbox-commercial.geminihe.org\",\n    \"audience\"",
                        with: "https://wrong-environment.example\",\n    \"audience\""
                    )
                ).path]
            ),
            .malformed
        )
    }

    func testLegacySDK11RemainsCompatibleButRejectsV2Trust() throws {
        let legacy = v1Configuration()
        let configuration = try loadRuntimeConfiguration(legacy)
        XCTAssertEqual(configuration.sdkVersion, "1.1.0")
        XCTAssertFalse(configuration.supportsDirectionLicenseV2)

        let withV2Trust = legacy.replacingOccurrences(
            of: "\n}",
            with: ",\n\(licenseV2TrustFragment())\n}"
        )
        XCTAssertEqual(
            MacCommercialRuntimeConfiguration.load(
                environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": try write(withV2Trust).path]
            ),
            .malformed
        )
    }

    func testV2AuthorizationUsesOnlyVerifiedEffectiveCapabilities() throws {
        let configuration = try loadRuntimeConfiguration(v2Configuration())
        let macToAndroid = CommercialDirectionCapability.macOSToAndroid.rawValue
        let macToHarmony = CommercialDirectionCapability.macOSToHarmonyOS.rawValue

        let authorized = try decodeOutcome(
            accessCapabilities: [macToAndroid],
            verified: verifiedLicense(
                entitled: [macToAndroid, macToHarmony],
                effective: [macToAndroid],
                unavailable: [macToHarmony]
            )
        )
        XCTAssertTrue(authorized.isAuthorized(
            for: "installation-macos-v2",
            configuration: configuration
        ))
        XCTAssertEqual(
            authorized.verifiedLicenseV2?.effectiveDirections,
            [.macOSToAndroid]
        )

        let genericOnly = try decodeOutcome(
            accessCapabilities: ["screen_cast"],
            verified: nil
        )
        XCTAssertFalse(genericOnly.isAuthorized(
            for: "installation-macos-v2",
            configuration: configuration
        ))

        let entitledButNotEffective = try decodeOutcome(
            accessCapabilities: [macToHarmony],
            verified: verifiedLicense(
                entitled: [macToAndroid, macToHarmony],
                effective: [macToHarmony],
                unavailable: [macToAndroid]
            )
        )
        XCTAssertTrue(entitledButNotEffective.isAuthorized(
            for: "installation-macos-v2",
            configuration: configuration
        ))
        XCTAssertFalse(
            entitledButNotEffective.verifiedLicenseV2?.effectiveDirections
                .contains(.macOSToAndroid) == true
        )

        let mismatchedAccess = try decodeOutcome(
            accessCapabilities: [macToAndroid],
            verified: verifiedLicense(
                entitled: [macToAndroid, macToHarmony],
                effective: [macToHarmony],
                unavailable: [macToAndroid]
            )
        )
        XCTAssertFalse(mismatchedAccess.isAuthorized(
            for: "installation-macos-v2",
            configuration: configuration
        ))
    }

    func testCanonicalProductionAvailabilityRemainsEmpty() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appendingPathComponent(
            "commercial/sdk/config-successor-v2.json"
        ))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let availability = try XCTUnwrap(object["productionAvailability"] as? [String: Any])
        XCTAssertEqual(availability["releaseEligibleDirections"] as? [String], [])
        XCTAssertEqual(availability["result"] as? String, "LOCKED")

        let direct = try XCTUnwrap(object["directLicenseV2"] as? [[String: Any]])
        let mac = try XCTUnwrap(direct.first { $0["platform"] as? String == "macos" })
        let configs = try XCTUnwrap(mac["operatorConfigs"] as? [String: Any])
        let production = try XCTUnwrap(configs["production"] as? [String: Any])
        XCTAssertNil(production["device"])
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-canonical-production-v2-\(UUID().uuidString).json")
        try JSONSerialization.data(withJSONObject: production).write(to: path, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        guard case let .configured(configuration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
        ) else { return XCTFail("canonical Mac production SDK 1.3 config must load") }
        XCTAssertEqual(configuration.environment, "production")
        XCTAssertEqual(configuration.sdkVersion, "1.3.0")
        XCTAssertTrue(configuration.supportsDirectionLicenseV2)
    }

    func testFormalBuildStopsBeforeSigningWhileV2SuccessorIsSourceOnly() throws {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let outputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-formal-v2-hold-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: outputDirectory,
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: outputDirectory) }
        let app = outputDirectory.appendingPathComponent("Superconnect.app")
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = [repository.appendingPathComponent("mac/build-app.sh").path, "--dist"]
        process.currentDirectoryURL = repository
        var environment = ProcessInfo.processInfo.environment
        environment["SC_APP_PATH"] = app.path
        environment["SC_CODESIGN_IDENTITY"] =
            "Developer ID Application: MUST NOT BE INSPECTED (INVALID)"
        environment["SC_MAC_EXPECTED_SIGNER_SHA256"] = String(repeating: "0", count: 64)
        process.environment = environment
        process.standardOutput = output
        process.standardError = output
        try process.run()
        process.waitUntilExit()
        let text = String(
            data: output.fileHandleForReading.readDataToEndOfFile(),
            encoding: .utf8
        ) ?? ""

        XCTAssertNotEqual(process.terminationStatus, 0)
        XCTAssertTrue(text.contains("mac_formal_runtime_successor_not_release_approved"))
        XCTAssertFalse(text.contains("compiling"))
        XCTAssertFalse(text.contains("assembling"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.path))
    }

    private func loadRuntimeConfiguration(
        _ document: String
    ) throws -> MacCommercialRuntimeConfiguration {
        let path = try write(document)
        guard case let .configured(configuration) = MacCommercialRuntimeConfiguration.load(
            environment: ["SC_MAC_COMMERCIAL_RUNTIME_CONFIG": path.path]
        ) else {
            throw MacCommercialRuntimeError.invalidConfiguration
        }
        return configuration
    }

    private func write(_ document: String) throws -> URL {
        let path = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-direction-v2-\(UUID().uuidString).json")
        try Data(document.utf8).write(to: path, options: .atomic)
        addTeardownBlock { try? FileManager.default.removeItem(at: path) }
        return path
    }

    private func v1Configuration() -> String {
        """
        {
          "contract":"COMMERCIAL-SDK-C-v1",
          "serviceOrigin":"https://sandbox-commercial.geminihe.org",
          "applicationId":"superconnect",
          "clientTargetId":"superconnect.macos.direct",
          "environment":"sandbox",
          "sdk":{"name":"commercial-sdk-c","version":"1.1.0","platform":"macos"},
          "trustedHostedFlowOrigins":["https://sandbox-commercial.geminihe.org"]
        }
        """
    }

    private func v2Configuration() -> String {
        """
        {
          "contract":"COMMERCIAL-SDK-C-v1",
          "serviceOrigin":"https://sandbox-commercial.geminihe.org",
          "applicationId":"superconnect",
          "clientTargetId":"superconnect.macos.direct",
          "environment":"sandbox",
          "sdk":{"name":"commercial-sdk-c","version":"1.3.0","platform":"macos"},
          "trustedHostedFlowOrigins":["https://sandbox-commercial.geminihe.org"],
        \(licenseV2TrustFragment())
        }
        """
    }

    private func licenseV2TrustFragment() -> String {
        """
          "licenseV2Trust":{
            "tokenType":"SC-LICENSE-v2",
            "issuer":"https://sandbox-commercial.geminihe.org",
            "audience":"com.superconnect.mac",
            "policyRevision":2,
            "verificationKeys":[{
              "keyId":"commercial-superconnect-sandbox-1",
              "publicKeySec1Base64Url":"BM2dLkAoqgnUZ_4d0W2sNvQCZR3UlihzhGpUr6v_H7BbkKT0_A4jyoONegsgkindEfTyAHZ_gWFL_r2I-MsL2Mk",
              "verifyFrom":1,
              "verifyUntil":4102444800
            }]
          }
        """
    }

    private func verifiedLicense(
        entitled: [String],
        effective: [String],
        unavailable: [String]
    ) -> [String: Any] {
        [
            "contract": "SC-LICENSE-V2-VERIFIED-C-v1",
            "grant": "supporter",
            "entitledCapabilities": entitled,
            "capabilities": effective,
            "unavailableCapabilities": unavailable,
            "policyRevision": 2,
            "availabilityRevision": 7,
            "entitlementVersion": 11,
            "issuedAt": 2_300_000_000,
            "validUntil": 2_300_003_600,
            "offlineUntil": 2_300_007_200,
            "validity": "online",
        ]
    }

    private func decodeOutcome(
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
}
