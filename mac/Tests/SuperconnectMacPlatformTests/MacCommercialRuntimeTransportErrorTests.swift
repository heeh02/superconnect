import Foundation
import SuperconnectBaselineEntitlement
import XCTest
@testable import SuperconnectMacCommercial

#if SC_COMMERCIAL_RUNTIME_SDK
import SuperconnectCommercialRuntimeFFI

@MainActor
final class MacCommercialRuntimeTransportErrorTests: XCTestCase {
    func testRejectedLocksAndUnavailableMayRetainLocallyVerifiedGrant() async throws {
        let vector = try loadGrantVector()
        for status in [
            Int32(SC_COMMERCIAL_TRANSPORT_REJECTED),
            Int32(SC_COMMERCIAL_TRANSPORT_UNAVAILABLE),
        ] {
            let worker = TransportErrorWorker(
                error: MacCommercialRuntimeError.sdkStatus(status)
            )
            let cache = TransportErrorCache(record: MacCommercialCachedGrant(
                token: Data(vector.token.utf8),
                deviceThumbprintSHA256: try Data(transportHex: vector.deviceKeyThumbprintHex),
                lastTrustedServerUnixSeconds: vector.lastTrustedServerUnixSeconds
            ))
            let fixture = try makeFixture(vector: vector, cache: cache)
            var callbackCount = 0
            var callbackGrant: CommercialRuntimeGrant?
            let client = MacCommercialRuntimeClient(
                configuration: fixture.configuration,
                grantRuntime: fixture.runtime,
                installationID: "install-runtime-client-1",
                worker: worker,
                opener: { _ in true },
                now: { Date(timeIntervalSince1970: TimeInterval(vector.wallClockUnixSeconds)) }
            )
            client.onAccessUpdate = { (grant: VerifiedCommercialGrant?) in
                callbackCount += 1
                callbackGrant = grant?.grant
            }

            client.requestRuntimeIntent(.restoreAccess)
            await eventually { client.canRequestRuntimeIntent && worker.commandCount == 1 }

            XCTAssertEqual(callbackCount, 1)
            if status == Int32(SC_COMMERCIAL_TRANSPORT_REJECTED) {
                XCTAssertNil(callbackGrant)
                XCTAssertEqual(fixture.provider.current, .locked)
                XCTAssertNil(cache.record)
                XCTAssertTrue(fixture.fence.revoked)
                XCTAssertFalse(fixture.fence.deleted)
            } else {
                XCTAssertEqual(callbackGrant, .supporter)
                XCTAssertEqual(fixture.provider.current, .supporter)
                XCTAssertNotNil(cache.record)
                XCTAssertFalse(fixture.fence.revoked)
                XCTAssertFalse(fixture.fence.deleted)
            }
        }
    }

    private func makeFixture(
        vector: TransportErrorGrantVector,
        cache: TransportErrorCache
    ) throws -> (
        configuration: MacCommercialRuntimeConfiguration,
        runtime: MacCommercialAccessRuntime,
        provider: StandardEntitlementProvider,
        fence: TransportErrorFence
    ) {
        let publicKey = try Data(transportHex: vector.publicKeySEC1Hex)
        let thumbprint = try Data(transportHex: vector.deviceKeyThumbprintHex)
        let license = try JSONDecoder().decode(
            MacCommercialLicenseConfiguration.self,
            from: Data("""
            {
              "contract":"superconnect.mac-commercial-license-config.v1",
              "environment":"STAGING",
              "issuer":"\(vector.issuer)",
              "audience":"\(vector.audience)",
              "refreshUrl":"https://license.runtime.test/v1/grants/refresh",
              "verificationKeys":[{
                "kid":"test-key-1",
                "publicKeySEC1Base64URL":"\(publicKey.scBase64URL)"
              }]
            }
            """.utf8)
        )
        let provider = StandardEntitlementProvider(.allDevice)
        let fence = TransportErrorFence()
        let runtime = try MacCommercialAccessRuntime(
            provider: provider,
            configuration: license,
            keyStore: TransportErrorKeyStore(identity: .init(
                publicKeySEC1: publicKey,
                thumbprintSHA256: thumbprint
            )),
            cache: cache,
            fence: fence
        )
        return (try runtimeConfiguration(), runtime, provider, fence)
    }

    private func runtimeConfiguration() throws -> MacCommercialRuntimeConfiguration {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("sc-mac-runtime-error-\(UUID().uuidString)")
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

    private func loadGrantVector() throws -> TransportErrorGrantVector {
        let repository = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        return try JSONDecoder().decode(
            TransportErrorGrantVector.self,
            from: Data(contentsOf: repository.appendingPathComponent(
                "commercial/test-vectors/sc-license-v1.json"
            ))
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

private final class TransportErrorWorker: MacCommercialRuntimeWorking, @unchecked Sendable {
    private let lock = NSLock()
    private let error: Error
    private var commands = 0

    init(error: Error) { self.error = error }
    func restart() {}
    func advance(command: MacCommercialRuntimeCommand) throws -> MacCommercialRuntimeOutcome {
        lock.lock()
        commands += 1
        lock.unlock()
        throw error
    }
    var commandCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return commands
    }
}

private final class TransportErrorCache: MacCommercialGrantCaching {
    var record: MacCommercialCachedGrant?
    init(record: MacCommercialCachedGrant?) { self.record = record }
    func load() -> MacCommercialCachedGrant? { record }
    func store(_ record: MacCommercialCachedGrant) { self.record = record }
    func remove() { record = nil }
}

private final class TransportErrorFence: MacCommercialAccessFencing {
    var deleted = false
    var revoked = false
    func isDeletionSet() -> Bool { deleted }
    func setDeletion() { deleted = true }
    func clearDeletion() { deleted = false }
    func isRevocationSet() -> Bool { revoked }
    func setRevocation() { revoked = true }
    func clearRevocation() { revoked = false }
}

private final class TransportErrorKeyStore: MacCommercialDeviceKeyProviding {
    private let identity: MacCommercialDeviceIdentity
    init(identity: MacCommercialDeviceIdentity) { self.identity = identity }
    func loadOrCreate() -> MacCommercialDeviceIdentity { identity }
    func sign(_ challenge: Data) -> Data { challenge }
}

private struct TransportErrorGrantVector: Decodable {
    let audience: String
    let deviceKeyThumbprintHex: String
    let issuer: String
    let lastTrustedServerUnixSeconds: UInt64
    let publicKeySEC1Hex: String
    let token: String
    let wallClockUnixSeconds: UInt64
}

private extension Data {
    init(transportHex value: String) throws {
        guard value.count.isMultiple(of: 2), value.allSatisfy(\.isHexDigit) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        var output = Data(capacity: value.count / 2)
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.index(index, offsetBy: 2)
            guard let byte = UInt8(value[index..<next], radix: 16) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            output.append(byte)
            index = next
        }
        self = output
    }
}
#endif
