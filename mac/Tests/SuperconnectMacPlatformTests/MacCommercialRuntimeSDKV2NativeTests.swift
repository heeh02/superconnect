import Foundation
import SuperconnectBaselineEntitlement
import XCTest
@testable import SuperconnectMacCommercial

#if SC_COMMERCIAL_RUNTIME_SDK
import SuperconnectCommercialRuntimeFFI

final class MacCommercialRuntimeSDKV2NativeTests: XCTestCase {
    func testRealSDKVerifiesOnlineAndOfflineGraceUsingEffectiveTime() throws {
        let fixture = try loadFixture()
        let client = try makeClient(fixture: fixture)
        defer { sc_commercial_client_destroy_v1(client) }

        let online = try verify(
            fixture.token,
            client: client,
            wallClock: fixture.issuedAt,
            lastTrustedServerTime: fixture.issuedAt
        )
        XCTAssertEqual(online.validity, .online)
        XCTAssertEqual(online.effectiveDirections, [.macOSToAndroid])
        XCTAssertTrue(online.entitledDirections.contains(.macOSToHarmonyOS))
        XCTAssertFalse(online.effectiveDirections.contains(.macOSToHarmonyOS))

        let grace = try verify(
            fixture.token,
            client: client,
            wallClock: fixture.validUntil + 1,
            lastTrustedServerTime: fixture.issuedAt
        )
        XCTAssertEqual(grace.validity, .offlineGrace)

        let trustedTimeWins = verifyStatus(
            fixture.token,
            client: client,
            wallClock: fixture.issuedAt,
            lastTrustedServerTime: fixture.offlineUntil + 1
        )
        XCTAssertEqual(trustedTimeWins, Int32(SC_COMMERCIAL_PROTOCOL_ERROR))
    }

    func testRealSDKRejectsExpiryFutureIssueAndDeviceBindingMismatch() throws {
        let fixture = try loadFixture()
        let client = try makeClient(fixture: fixture)
        defer { sc_commercial_client_destroy_v1(client) }

        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: client,
                wallClock: fixture.offlineUntil + 1,
                lastTrustedServerTime: fixture.issuedAt
            ),
            Int32(SC_COMMERCIAL_PROTOCOL_ERROR)
        )
        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: client,
                wallClock: fixture.issuedAt - 301,
                lastTrustedServerTime: fixture.issuedAt - 301
            ),
            Int32(SC_COMMERCIAL_PROTOCOL_ERROR)
        )

        let wrongDevice = try makeClient(
            fixture: fixture,
            deviceThumbprint: String(repeating: "E", count: 43)
        )
        defer { sc_commercial_client_destroy_v1(wrongDevice) }
        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: wrongDevice,
                wallClock: fixture.issuedAt,
                lastTrustedServerTime: fixture.issuedAt
            ),
            Int32(SC_COMMERCIAL_PROTOCOL_ERROR)
        )
    }

    func testRealSDKRejectsAudienceEnvironmentPolicyAndLegacyNegotiationMismatch() throws {
        let fixture = try loadFixture()
        let wrongAudience = try makeClient(fixture: fixture, audience: "com.superconnect.other")
        defer { sc_commercial_client_destroy_v1(wrongAudience) }
        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: wrongAudience,
                wallClock: fixture.issuedAt,
                lastTrustedServerTime: fixture.issuedAt
            ),
            Int32(SC_COMMERCIAL_PROTOCOL_ERROR)
        )

        let wrongEnvironment = try makeClient(
            fixture: fixture,
            origin: "https://production-commercial.fixture",
            environment: "production"
        )
        defer { sc_commercial_client_destroy_v1(wrongEnvironment) }
        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: wrongEnvironment,
                wallClock: fixture.issuedAt,
                lastTrustedServerTime: fixture.issuedAt
            ),
            Int32(SC_COMMERCIAL_PROTOCOL_ERROR)
        )

        XCTAssertEqual(
            createStatus(configuration: configuration(
                fixture: fixture,
                policyRevision: 1
            )).status,
            Int32(SC_COMMERCIAL_INVALID_ARGUMENT)
        )
        let legacy = createStatus(configuration: legacyConfiguration(fixture: fixture))
        XCTAssertEqual(legacy.status, Int32(SC_COMMERCIAL_OK))
        let legacyClient = try XCTUnwrap(legacy.client)
        defer { sc_commercial_client_destroy_v1(legacyClient) }
        XCTAssertEqual(
            verifyStatus(
                fixture.token,
                client: legacyClient,
                wallClock: fixture.issuedAt,
                lastTrustedServerTime: fixture.issuedAt
            ),
            Int32(SC_COMMERCIAL_INVALID_ARGUMENT)
        )
    }

    private func makeClient(
        fixture: Fixture,
        deviceThumbprint: String? = nil,
        audience: String? = nil,
        origin: String? = nil,
        environment: String = "sandbox"
    ) throws -> OpaquePointer {
        let result = createStatus(configuration: configuration(
            fixture: fixture,
            deviceThumbprint: deviceThumbprint,
            audience: audience,
            origin: origin,
            environment: environment
        ))
        XCTAssertEqual(result.status, Int32(SC_COMMERCIAL_OK))
        return try XCTUnwrap(result.client)
    }

    private func createStatus(configuration: Data) -> (status: Int32, client: OpaquePointer?) {
        var client: OpaquePointer?
        let status = configuration.withUnsafeBytes { bytes in
            sc_commercial_client_create_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &client
            )
        }
        return (status, client)
    }

    private func verify(
        _ token: String,
        client: OpaquePointer,
        wallClock: UInt64,
        lastTrustedServerTime: UInt64
    ) throws -> MacCommercialVerifiedLicenseV2 {
        var bytes = ScCommercialBytesV1(data: nil, len: 0, capacity: 0)
        let tokenData = Data(token.utf8)
        let status = tokenData.withUnsafeBytes { tokenBytes in
            sc_commercial_client_verify_cached_license_v2(
                client,
                tokenBytes.bindMemory(to: UInt8.self).baseAddress,
                tokenBytes.count,
                wallClock,
                lastTrustedServerTime,
                &bytes
            )
        }
        XCTAssertEqual(status, Int32(SC_COMMERCIAL_OK))
        defer { sc_commercial_bytes_free_v1(&bytes) }
        let data = try XCTUnwrap(bytes.data).withMemoryRebound(
            to: UInt8.self,
            capacity: bytes.len
        ) { Data(bytes: $0, count: bytes.len) }
        return try JSONDecoder().decode(MacCommercialVerifiedLicenseV2.self, from: data)
    }

    private func verifyStatus(
        _ token: String,
        client: OpaquePointer,
        wallClock: UInt64,
        lastTrustedServerTime: UInt64
    ) -> Int32 {
        var bytes = ScCommercialBytesV1(data: nil, len: 0, capacity: 0)
        let tokenData = Data(token.utf8)
        let status = tokenData.withUnsafeBytes { tokenBytes in
            sc_commercial_client_verify_cached_license_v2(
                client,
                tokenBytes.bindMemory(to: UInt8.self).baseAddress,
                tokenBytes.count,
                wallClock,
                lastTrustedServerTime,
                &bytes
            )
        }
        sc_commercial_bytes_free_v1(&bytes)
        return status
    }

    private func configuration(
        fixture: Fixture,
        deviceThumbprint: String? = nil,
        audience: String? = nil,
        origin: String? = nil,
        environment: String = "sandbox",
        policyRevision: UInt64 = 2
    ) -> Data {
        let origin = origin ?? fixture.issuer
        return try! JSONSerialization.data(withJSONObject: [
            "contract": "COMMERCIAL-SDK-C-v1",
            "serviceOrigin": origin,
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.macos.direct",
            "environment": environment,
            "sdk": ["name": "commercial-sdk-c", "version": "1.3.0", "platform": "macos"],
            "device": [
                "installationId": "installation-mac-native-v2-fixture",
                "publicKeyThumbprint": deviceThumbprint ?? fixture.deviceThumbprintBase64Url,
            ],
            "trustedHostedFlowOrigins": [origin],
            "licenseV2Trust": [
                "tokenType": "SC-LICENSE-v2",
                "issuer": origin,
                "audience": audience ?? fixture.audience,
                "policyRevision": policyRevision,
                "verificationKeys": [[
                    "keyId": fixture.keyId,
                    "publicKeySec1Base64Url": fixture.verificationKeySec1Base64Url,
                    "verifyFrom": fixture.issuedAt - 1,
                    "verifyUntil": fixture.offlineUntil + 1,
                ]],
            ],
        ])
    }

    private func legacyConfiguration(fixture: Fixture) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "contract": "COMMERCIAL-SDK-C-v1",
            "serviceOrigin": fixture.issuer,
            "applicationId": "superconnect",
            "clientTargetId": "superconnect.macos.direct",
            "environment": "sandbox",
            "sdk": ["name": "commercial-sdk-c", "version": "1.1.0", "platform": "macos"],
            "device": [
                "installationId": "installation-mac-native-v2-fixture",
                "publicKeyThumbprint": fixture.deviceThumbprintBase64Url,
            ],
            "trustedHostedFlowOrigins": [fixture.issuer],
        ])
    }

    private func loadFixture() throws -> Fixture {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .appendingPathComponent("sc-license-v2-native-fixture.json")
        return try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }

    private struct Fixture: Decodable {
        let contract: String
        let producerSourceGitSha: String
        let issuer: String
        let audience: String
        let keyId: String
        let verificationKeySec1Base64Url: String
        let deviceThumbprintBase64Url: String
        let issuedAt: UInt64
        let validUntil: UInt64
        let offlineUntil: UInt64
        let token: String
    }
}
#endif
