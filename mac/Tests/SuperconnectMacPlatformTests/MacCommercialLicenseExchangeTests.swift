import Foundation
import XCTest
import SuperconnectBaselineEntitlement
@testable import SuperconnectMacCommercial

@MainActor
final class MacCommercialLicenseExchangeTests: XCTestCase {
    func testRefreshUsesAccountFreeStrictWireAndAcceptsOnlyVerifiedGrant() async throws {
        let fixture = try ExchangeFixture.load()
        let provider = StandardEntitlementProvider()
        let cache = ExchangeCache()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try fixture.configuration(),
            keyStore: ExchangeKeyStore(fixture: fixture),
            cache: cache,
            fence: AccountDeletionTestFence()
        )
        let transport = ExchangeTransport(
            challenge: fixture.refreshChallenge,
            enrollment: fixture.enrollmentResponse,
            grant: fixture.grantResponse
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime, transport: transport, audience: fixture.audience)
        let verified = try await exchange.refresh(
            now: Date(timeIntervalSince1970: 2_000_000_005))
        XCTAssertEqual(verified.grant, .supporter)
        XCTAssertEqual(verified.grantVersion, 1)
        XCTAssertEqual(provider.current, .supporter)
        XCTAssertNotNil(cache.record)

        let challenge = try XCTUnwrap(transport.challengeRequests.first)
        let challengeObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: challenge) as? [String: Any])
        XCTAssertEqual(Set(challengeObject.keys), ["operation", "audience"])
        XCTAssertNil(challengeObject["account"])
        XCTAssertEqual(challengeObject["operation"] as? String, "refresh")
        XCTAssertEqual(challengeObject["audience"] as? String, fixture.audience)

        let proof = try XCTUnwrap(transport.refreshRequests.first)
        let proofObject = try XCTUnwrap(
            JSONSerialization.jsonObject(with: proof) as? [String: Any])
        XCTAssertEqual(Set(proofObject.keys), [
            "challengeId", "publicKeySEC1Base64URL", "signatureDERBase64URL",
        ])
        XCTAssertNil(proofObject["account"])
        XCTAssertEqual(
            proofObject["publicKeySEC1Base64URL"] as? String,
            fixture.devicePublicKey.base64URL
        )
        XCTAssertEqual(
            proofObject["signatureDERBase64URL"] as? String,
            fixture.signatureDER.base64URL
        )
    }

    func testEnrollmentReceiptMatchesProofKeyAndDoesNotUnlock() async throws {
        let fixture = try ExchangeFixture.load()
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try fixture.configuration(),
            keyStore: ExchangeKeyStore(fixture: fixture),
            cache: ExchangeCache(),
            fence: AccountDeletionTestFence()
        )
        let transport = ExchangeTransport(
            challenge: try fixture.challenge(operation: "enroll"),
            enrollment: fixture.enrollmentResponse,
            grant: fixture.grantResponse
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime, transport: transport, audience: fixture.audience)
        let enrollment = try await exchange.enroll()
        XCTAssertEqual(enrollment.deviceThumbprintSHA256, fixture.deviceThumbprint)
        XCTAssertTrue(enrollment.changed)
        XCTAssertEqual(provider.current, .locked)
        XCTAssertTrue(transport.refreshRequests.isEmpty)
    }

    func testEnrollmentRejectsMismatchedDeviceBindingAndDoesNotUnlock() async throws {
        let fixture = try ExchangeFixture.load()
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try fixture.configuration(),
            keyStore: ExchangeKeyStore(fixture: fixture),
            cache: ExchangeCache(),
            fence: AccountDeletionTestFence()
        )
        let transport = ExchangeTransport(
            challenge: try fixture.challenge(operation: "enroll"),
            enrollment: try fixture.enrollment(overrides: [
                "deviceKeyThumbprintBase64URL": Data(repeating: 0x55, count: 32).base64URL,
            ]),
            grant: fixture.grantResponse
        )
        let exchange = MacCommercialLicenseExchange(
            runtime: runtime, transport: transport, audience: fixture.audience)
        do {
            _ = try await exchange.enroll()
            XCTFail("mismatched device binding must fail closed")
        } catch {
            XCTAssertEqual(error as? MacCommercialLicenseServiceWireError, .deviceBinding)
        }
        XCTAssertEqual(provider.current, .locked)
    }

    func testStrictResponsesRejectUnknownAudiencePaddingAndLongLifetime() throws {
        let fixture = try ExchangeFixture.load()
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            try fixture.challenge(extra: ["account": "attacker"]),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            try fixture.challenge(overrides: ["audience": "com.example.other"]),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            try fixture.challenge(overrides: [
                "expiresAtUnixSeconds": NSNumber(value: UInt64(2_000_000_400)),
            ]),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            try fixture.challenge(overrides: ["nonceBase64URL": "Ig=="]),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
        let duplicate = String(decoding: fixture.refreshChallenge, as: UTF8.self)
            .replacingOccurrences(
                of: "\"contract\":",
                with: "\"contract\":\"SC-LICENSE-HTTP-v1\",\"contract\":"
            )
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            Data(duplicate.utf8),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
        XCTAssertThrowsError(try MacCommercialLicenseServiceWire.decodeChallenge(
            try fixture.challenge(overrides: ["authenticatedServerTimeUnixSeconds": true]),
            expectedOperation: .refresh,
            expectedAudience: fixture.audience
        ))
    }
}

@MainActor
private final class ExchangeTransport: MacCommercialLicenseTransporting {
    let challenge: Data
    let enrollment: Data
    let grant: Data
    private(set) var challengeRequests = [Data]()
    private(set) var enrollmentRequests = [Data]()
    private(set) var refreshRequests = [Data]()

    init(challenge: Data, enrollment: Data, grant: Data) {
        self.challenge = challenge
        self.enrollment = enrollment
        self.grant = grant
    }

    func requestChallenge(_ body: Data) async throws -> Data {
        challengeRequests.append(body)
        return challenge
    }

    func submitEnrollment(_ body: Data) async throws -> Data {
        enrollmentRequests.append(body)
        return enrollment
    }

    func submitRefresh(_ body: Data) async throws -> Data {
        refreshRequests.append(body)
        return grant
    }
}

private final class ExchangeKeyStore: MacCommercialDeviceKeyProviding {
    let fixture: ExchangeFixture
    init(fixture: ExchangeFixture) { self.fixture = fixture }
    func loadOrCreate() throws -> MacCommercialDeviceIdentity {
        .init(
            publicKeySEC1: fixture.devicePublicKey,
            thumbprintSHA256: fixture.deviceThumbprint
        )
    }
    func sign(_ challenge: Data) throws -> Data { fixture.signatureDER }
}

private final class ExchangeCache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) { self.record = record }
    func remove() throws { record = nil }
}

private struct ExchangeFixture {
    let root: [String: Any]
    let audience: String
    let issuer: String
    let licensePublicKey: Data
    let devicePublicKey: Data
    let deviceThumbprint: Data
    let signatureDER: Data
    let refreshChallenge: Data
    let enrollmentResponse: Data
    let grantResponse: Data

    static func load() throws -> Self {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appendingPathComponent(
            "commercial/test-vectors/sc-license-service-exchange-v1.json"))
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try Self(
            root: root,
            audience: XCTUnwrap(root["audience"] as? String),
            issuer: XCTUnwrap(root["issuer"] as? String),
            licensePublicKey: Data(strictHex: XCTUnwrap(
                root["licensePublicKeySEC1Hex"] as? String)),
            devicePublicKey: Data(strictHex: XCTUnwrap(
                root["devicePublicKeySEC1Hex"] as? String)),
            deviceThumbprint: Data(strictHex: XCTUnwrap(
                root["deviceKeyThumbprintHex"] as? String)),
            signatureDER: Data(strictHex: XCTUnwrap(root["signatureDERHex"] as? String)),
            refreshChallenge: try nested(root, "refreshChallenge"),
            enrollmentResponse: try nested(root, "enrollmentResponse"),
            grantResponse: try nested(root, "grantResponse")
        )
    }

    func configuration() throws -> MacCommercialLicenseConfiguration {
        let document = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"\(issuer)",
          "audience":"\(audience)",
          "refreshUrl":"https://license.superconnect.test/v1/grants/refresh",
          "verificationKeys":[{"kid":"test-key-1","publicKeySEC1Base64URL":"\(licensePublicKey.base64URL)"}]
        }
        """
        return try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: Data(document.utf8))
    }

    func challenge(
        operation: String? = nil,
        overrides: [String: Any] = [:],
        extra: [String: Any] = [:]
    ) throws -> Data {
        var value = try XCTUnwrap(root["refreshChallenge"] as? [String: Any])
        if let operation { value["operation"] = operation }
        for (key, entry) in overrides { value[key] = entry }
        for (key, entry) in extra { value[key] = entry }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    func enrollment(overrides: [String: Any]) throws -> Data {
        var value = try XCTUnwrap(root["enrollmentResponse"] as? [String: Any])
        for (key, entry) in overrides { value[key] = entry }
        return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    private static func nested(_ root: [String: Any], _ key: String) throws -> Data {
        try JSONSerialization.data(
            withJSONObject: XCTUnwrap(root[key] as? [String: Any]), options: [.sortedKeys])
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
