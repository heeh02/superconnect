import Foundation
import XCTest
import SuperconnectBaselineEntitlement
@testable import SuperconnectMacCommercial

final class MacCommercialDeviceProofTests: XCTestCase {
    private struct Vector: Decodable {
        let contract: String
        let operation: String
        let audience: String
        let challengeId: String
        let nonceHex: String
        let expiresAtUnixSeconds: UInt64
        let publicKeySEC1Hex: String
        let messageHex: String
    }

    func testSwiftMessageMatchesCanonicalRustVector() throws {
        let vector = try loadVector()
        XCTAssertEqual(vector.contract, "SC-DEVICE-PROOF-v1")
        XCTAssertEqual(vector.operation, "refresh")
        let message = try MacCommercialDeviceProofMessage.make(
            challenge: MacCommercialDeviceProofChallenge(
                id: vector.challengeId,
                operation: .refresh,
                audience: vector.audience,
                nonce: try Data(strictHex: vector.nonceHex),
                expiresAtUnixSeconds: vector.expiresAtUnixSeconds
            ),
            publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex)
        )
        XCTAssertEqual(message, try Data(strictHex: vector.messageHex))
    }

    func testRuntimeSignsCanonicalProofWithoutGrantingAccess() throws {
        let vector = try loadVector()
        let publicKey = try Data(strictHex: vector.publicKeySEC1Hex)
        let keyStore = FakeProofKeyStore(publicKey: publicKey)
        let provider = StandardEntitlementProvider()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: try configured(vector),
            keyStore: keyStore,
            cache: EmptyProofCache()
        )
        let proof = try runtime.makeDeviceProof(for: MacCommercialDeviceProofChallenge(
            id: vector.challengeId,
            operation: .refresh,
            audience: vector.audience,
            nonce: try Data(strictHex: vector.nonceHex),
            expiresAtUnixSeconds: vector.expiresAtUnixSeconds
        ))
        XCTAssertEqual(proof.challengeID, vector.challengeId)
        XCTAssertEqual(proof.publicKeySEC1, publicKey)
        XCTAssertEqual(proof.signatureDER, keyStore.signature)
        XCTAssertEqual(keyStore.lastMessage, try Data(strictHex: vector.messageHex))
        XCTAssertEqual(provider.current, .locked)
    }

    func testMalformedProofInputsFailClosed() throws {
        let vector = try loadVector()
        let publicKey = try Data(strictHex: vector.publicKeySEC1Hex)
        XCTAssertThrowsError(try MacCommercialDeviceProofMessage.make(
            challenge: .init(
                id: "bad\nidentifier",
                operation: .enroll,
                audience: vector.audience,
                nonce: Data(repeating: 1, count: 32),
                expiresAtUnixSeconds: 1
            ),
            publicKeySEC1: publicKey
        )) { XCTAssertEqual($0 as? MacCommercialDeviceProofError, .identifier) }
        XCTAssertThrowsError(try MacCommercialDeviceProofMessage.make(
            challenge: .init(
                id: "challenge",
                operation: .enroll,
                audience: vector.audience,
                nonce: Data(repeating: 0, count: 32),
                expiresAtUnixSeconds: 1
            ),
            publicKeySEC1: publicKey
        )) { XCTAssertEqual($0 as? MacCommercialDeviceProofError, .nonce) }
        XCTAssertThrowsError(try MacCommercialDeviceProofMessage.make(
            challenge: .init(
                id: "challenge",
                operation: .enroll,
                audience: vector.audience,
                nonce: Data(repeating: 1, count: 32),
                expiresAtUnixSeconds: 1
            ),
            publicKeySEC1: Data(repeating: 4, count: 64)
        )) { XCTAssertEqual($0 as? MacCommercialDeviceProofError, .publicKey) }
    }

    func testRuntimeRejectsUnconfiguredAndWrongAudienceBeforeSigning() throws {
        let vector = try loadVector()
        let publicKey = try Data(strictHex: vector.publicKeySEC1Hex)
        let keyStore = FakeProofKeyStore(publicKey: publicKey)
        let challenge = MacCommercialDeviceProofChallenge(
            id: vector.challengeId,
            operation: .refresh,
            audience: vector.audience,
            nonce: try Data(strictHex: vector.nonceHex),
            expiresAtUnixSeconds: vector.expiresAtUnixSeconds
        )
        let unconfiguredRuntime = try MacCommercialAccessRuntime(
            provider: StandardEntitlementProvider(),
            configuration: try unconfigured(),
            keyStore: keyStore,
            cache: EmptyProofCache()
        )
        XCTAssertThrowsError(try unconfiguredRuntime.makeDeviceProof(for: challenge)) {
            XCTAssertEqual($0 as? MacCommercialDeviceProofError, .unconfigured)
        }
        let configuredRuntime = try MacCommercialAccessRuntime(
            provider: StandardEntitlementProvider(),
            configuration: try configured(vector),
            keyStore: keyStore,
            cache: EmptyProofCache()
        )
        XCTAssertThrowsError(try configuredRuntime.makeDeviceProof(for: .init(
            id: challenge.id,
            operation: challenge.operation,
            audience: "com.example.unlisted",
            nonce: challenge.nonce,
            expiresAtUnixSeconds: challenge.expiresAtUnixSeconds
        ))) { XCTAssertEqual($0 as? MacCommercialDeviceProofError, .audience) }
        XCTAssertTrue(keyStore.lastMessage.isEmpty)
    }

    private func loadVector() throws -> Vector {
        try JSONDecoder().decode(Vector.self, from: Data(contentsOf: repository.appendingPathComponent(
            "commercial/test-vectors/sc-device-proof-v1.json"
        )))
    }

    private func unconfigured() throws -> MacCommercialLicenseConfiguration {
        let document = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"UNCONFIGURED",
          "issuer":null,
          "audience":"com.superconnect.mac",
          "refreshUrl":null,
          "checkoutUrl":null,
          "verificationKeys":[]
        }
        """
        return try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: Data(document.utf8)
        )
    }

    private func configured(_ vector: Vector) throws -> MacCommercialLicenseConfiguration {
        let document = """
        {
          "contract":"superconnect.mac-commercial-license-config.v1",
          "environment":"STAGING",
          "issuer":"https://license.superconnect.test",
          "audience":"\(vector.audience)",
          "refreshUrl":"https://license.superconnect.test/v1/grants/refresh",
          "verificationKeys":[{"kid":"proof-test","publicKeySEC1Base64URL":"\(try Data(strictHex: vector.publicKeySEC1Hex).base64URL)"}]
        }
        """
        return try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self, from: Data(document.utf8)
        )
    }

    private var repository: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private final class FakeProofKeyStore: MacCommercialDeviceKeyProviding {
    let publicKey: Data
    let signature = Data([0x30, 0x00])
    var lastMessage = Data()
    init(publicKey: Data) { self.publicKey = publicKey }
    func loadOrCreate() throws -> MacCommercialDeviceIdentity {
        MacCommercialDeviceIdentity(
            publicKeySEC1: publicKey,
            thumbprintSHA256: Data(repeating: 0x44, count: 32)
        )
    }
    func sign(_ challenge: Data) throws -> Data {
        lastMessage = challenge
        return signature
    }
}

private final class EmptyProofCache: MacCommercialGrantCaching {
    func load() -> MacCommercialCachedGrant? { nil }
    func store(_ record: MacCommercialCachedGrant) {}
    func remove() throws {}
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
