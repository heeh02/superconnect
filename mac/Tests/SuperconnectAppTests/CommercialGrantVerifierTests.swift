import Foundation
import XCTest
import SuperconnectBaselineEntitlement

final class CommercialGrantVerifierTests: XCTestCase {
    private struct Vector: Decodable {
        struct Expected: Decodable {
            let grant: String
            let validity: String
            let issuedAtUnixSeconds: UInt64
            let expiresAtUnixSeconds: UInt64
            let offlineGraceUntilUnixSeconds: UInt64
            let grantVersion: UInt64
        }

        let issuer: String
        let audience: String
        let wallClockUnixSeconds: UInt64
        let lastTrustedServerUnixSeconds: UInt64
        let deviceKeyThumbprintHex: String
        let publicKeySEC1Hex: String
        let token: String
        let expected: Expected
    }

    func testSwiftWrapperMatchesCanonicalRustVector() throws {
        let vector = try loadVector()
        let verified = try CommercialGrantVerifier().verify(
            token: Data(vector.token.utf8),
            publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex),
            issuer: vector.issuer,
            audience: vector.audience,
            deviceKeyThumbprint: try Data(strictHex: vector.deviceKeyThumbprintHex),
            wallClock: Date(timeIntervalSince1970: TimeInterval(vector.wallClockUnixSeconds)),
            lastTrustedServerTime: Date(
                timeIntervalSince1970: TimeInterval(vector.lastTrustedServerUnixSeconds)
            )
        )
        XCTAssertEqual(verified.grant, .supporter)
        XCTAssertEqual(verified.validity, .online)
        XCTAssertEqual(UInt64(verified.issuedAt.timeIntervalSince1970), vector.expected.issuedAtUnixSeconds)
        XCTAssertEqual(UInt64(verified.expiresAt.timeIntervalSince1970), vector.expected.expiresAtUnixSeconds)
        XCTAssertEqual(
            UInt64(verified.offlineGraceUntil.timeIntervalSince1970),
            vector.expected.offlineGraceUntilUnixSeconds
        )
        XCTAssertEqual(verified.grantVersion, vector.expected.grantVersion)
    }

    func testSwiftWrapperRejectsWrongDeviceBinding() throws {
        let vector = try loadVector()
        XCTAssertThrowsError(try CommercialGrantVerifier().verify(
            token: Data(vector.token.utf8),
            publicKeySEC1: try Data(strictHex: vector.publicKeySEC1Hex),
            issuer: vector.issuer,
            audience: vector.audience,
            deviceKeyThumbprint: Data(repeating: 0x45, count: 32),
            wallClock: Date(timeIntervalSince1970: TimeInterval(vector.wallClockUnixSeconds)),
            lastTrustedServerTime: Date(
                timeIntervalSince1970: TimeInterval(vector.lastTrustedServerUnixSeconds)
            )
        ))
    }

    private func loadVector() throws -> Vector {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let data = try Data(contentsOf: repository.appendingPathComponent(
            "commercial/test-vectors/sc-license-v1.json"
        ))
        return try JSONDecoder().decode(Vector.self, from: data)
    }
}

private extension Data {
    init(strictHex: String) throws {
        guard strictHex.count.isMultiple(of: 2),
              strictHex.allSatisfy({ $0.isHexDigit }) else {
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
}
