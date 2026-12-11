import Foundation

private enum TestFailure: Error {
    case vector, wire, endpoint, binding, grant, cache
}

private final class FakeDeviceKey: IPadCommercialDeviceKeyProviding {
    let identityValue: IPadCommercialDeviceIdentity
    let signature: Data
    private(set) var messages: [Data] = []

    init(identity: IPadCommercialDeviceIdentity, signature: Data) {
        identityValue = identity
        self.signature = signature
    }

    func loadOrCreate() throws -> IPadCommercialDeviceIdentity { identityValue }
    func sign(_ challenge: Data) throws -> Data {
        messages.append(challenge)
        return signature
    }
}

private final class FakeGrantCache: IPadCommercialGrantCaching {
    var value: IPadCommercialCachedGrant?
    var storeFails = false
    var removeSucceeds = true
    private(set) var removals = 0
    func load() -> IPadCommercialCachedGrant? { value }
    func store(_ record: IPadCommercialCachedGrant) throws {
        if storeFails { throw TestFailure.cache }
        value = record
    }
    @discardableResult
    func remove() -> Bool {
        removals += 1
        guard removeSucceeds else { return false }
        value = nil
        return true
    }
}

private final class FakeDeletionFence: IPadCommercialDeletionFencing {
    var value: IPadCommercialDeletionFenceState?
    var persistFails = false
    var clearFails = false
    private(set) var clearCalls = 0

    func state() throws -> IPadCommercialDeletionFenceState? { value }
    func persist(_ state: IPadCommercialDeletionFenceState) throws {
        if persistFails { throw TestFailure.cache }
        value = state
    }
    func clear() throws {
        clearCalls += 1
        if clearFails { throw TestFailure.cache }
        value = nil
    }
}

@MainActor
private final class FakeLicenseTransport: IPadCommercialLicenseTransporting {
    let enrollment: Data
    let grant: Data
    let audience: String
    private(set) var operations: [String] = []

    init(enrollment: Data, grant: Data, audience: String) {
        self.enrollment = enrollment
        self.grant = grant
        self.audience = audience
    }

    func requestChallenge(_ body: Data) async throws -> Data {
        let request = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        let operation = request["operation"] as! String
        operations.append(operation)
        return try JSONSerialization.data(withJSONObject: [
            "contract": "SC-LICENSE-HTTP-v1",
            "operation": operation,
            "audience": audience,
            "challengeId": "\(operation)-ipad-vector-1",
            "nonceBase64URL": "IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI",
            "expiresAtUnixSeconds": 2_000_000_122,
            "authenticatedServerTimeUnixSeconds": 2_000_000_002,
        ], options: [.sortedKeys])
    }

    func submitEnrollment(_ body: Data) async throws -> Data {
        try validateProof(body)
        return enrollment
    }

    func submitRefresh(_ body: Data) async throws -> Data {
        try validateProof(body)
        return grant
    }

    private func validateProof(_ body: Data) throws {
        let value = try JSONSerialization.jsonObject(with: body) as! [String: Any]
        guard Set(value.keys) == [
            "challengeId", "publicKeySEC1Base64URL", "signatureDERBase64URL",
        ] else { throw TestFailure.wire }
    }
}

@main
struct IPadCommercialGrantExchangeCheck {
    static let audience = "com.superconnect.ipad"

    @MainActor
    static func main() async throws {
        let vector = try loadVector()
        let publicKey = try data(hex: vector["devicePublicKeySEC1Hex"] as! String)
        let thumbprint = try data(hex: vector["deviceKeyThumbprintHex"] as! String)
        let signature = try data(hex: vector["signatureDERHex"] as! String)
        let licenseKey = try data(hex: vector["licensePublicKeySEC1Hex"] as! String)
        let keyStore = FakeDeviceKey(
            identity: IPadCommercialDeviceIdentity(
                publicKeySEC1: publicKey, thumbprintSHA256: thumbprint
            ),
            signature: signature
        )
        let cache = FakeGrantCache()
        let deletionFence = FakeDeletionFence()
        let configuration = IPadCommercialLicenseConfiguration(
            contract: "superconnect.ipados-commercial-license-config.v1",
            environment: .staging,
            issuer: vector["issuer"] as? String,
            audience: audience,
            grantExchangeURL: URL(
                string: "https://license.superconnect.test/v1/grants/refresh"
            ),
            storeVerificationURL: URL(
                string: "https://license.superconnect.test/v1/store/verify"
            ),
            supporterProductID: "com.superconnect.commercial.supporter6.v1",
            allDeviceProductID: "com.superconnect.commercial.all-device66.v1",
            verificationKeys: [IPadCommercialLicenseConfiguration.VerificationKey(
                kid: "test-key-1",
                publicKeySEC1Base64URL: licenseKey.canonicalBase64URL
            )]
        )
        let runtime = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: deletionFence
        )
        let transport = FakeLicenseTransport(
            enrollment: try json(vector["enrollmentResponse"]!),
            grant: try json(vector["grantResponse"]!),
            audience: audience
        )
        let exchange = IPadCommercialLicenseExchange(
            runtime: runtime, transport: transport, audience: audience
        )
        let enrollment = try await exchange.enroll()
        guard enrollment.deviceThumbprintSHA256 == thumbprint else { throw TestFailure.binding }
        let grant = try await exchange.refresh(
            now: Date(timeIntervalSince1970: 2_000_000_005)
        )
        guard grant.grant == .supporter, grant.version == 1,
              transport.operations == ["enroll", "refresh"], keyStore.messages.count == 2,
              cache.value?.deviceThumbprintSHA256 == thumbprint else {
            throw TestFailure.grant
        }
        let restored = try runtime.restoreCachedGrant(
            now: Date(timeIntervalSince1970: 2_000_000_006)
        )
        guard restored.grant == .supporter else { throw TestFailure.cache }

        try strictWireRejectsAmbiguity()
        try cacheDeviceMismatchFailsClosed(
            configuration: configuration,
            token: cache.value!.token,
            keyStore: keyStore
        )
        try invalidCachedTokenIsRemoved(
            configuration: configuration,
            token: cache.value!.token,
            keyStore: keyStore
        )
        try rollbackServerTimeCannotReviveExpiredGrant(
            configuration: configuration,
            token: cache.value!.token,
            keyStore: keyStore
        )
        try duplicateGrantHeaderIsRejected(
            configuration: configuration,
            keyStore: keyStore
        )
        try deletionFenceSurvivesRestartAndRemovalFailure(
            configuration: configuration,
            token: cache.value!.token,
            keyStore: keyStore
        )
        print("ipados_commercial_grant_exchange_ok")
    }

    static func strictWireRejectsAmbiguity() throws {
        let duplicate = Data(
            #"{"contract":"SC-LICENSE-HTTP-v1","operation":"refresh","operation":"enroll","audience":"com.superconnect.ipad","challengeId":"c","nonceBase64URL":"IiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiIiI","expiresAtUnixSeconds":2000000122,"authenticatedServerTimeUnixSeconds":2000000002}"#.utf8
        )
        do {
            _ = try IPadCommercialLicenseServiceWire.decodeChallenge(
                duplicate, expectedOperation: .refresh, expectedAudience: audience
            )
            throw TestFailure.wire
        } catch IPadCommercialLicenseWireError.input {}
        do {
            _ = try IPadCommercialLicenseServiceEndpoints(
                refreshURL: URL(string: "http://license.superconnect.test/v1/grants/refresh")!
            )
            throw TestFailure.endpoint
        } catch IPadCommercialHTTPError.endpoint {}
    }

    private static func cacheDeviceMismatchFailsClosed(
        configuration: IPadCommercialLicenseConfiguration,
        token: Data,
        keyStore: FakeDeviceKey
    ) throws {
        let cache = FakeGrantCache()
        cache.value = IPadCommercialCachedGrant(
            token: token,
            deviceThumbprintSHA256: Data(repeating: 0xaa, count: 32),
            lastTrustedServerUnixSeconds: 2_000_000_005
        )
        let runtime = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: FakeDeletionFence()
        )
        do {
            _ = try runtime.restoreCachedGrant(
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.cache
        } catch IPadCommercialAccessError.deviceBinding {}
        guard cache.value == nil, cache.removals == 1 else { throw TestFailure.cache }
    }

    private static func invalidCachedTokenIsRemoved(
        configuration: IPadCommercialLicenseConfiguration,
        token: Data,
        keyStore: FakeDeviceKey
    ) throws {
        let cache = FakeGrantCache()
        var invalid = token
        invalid.append(0)
        cache.value = IPadCommercialCachedGrant(
            token: invalid,
            deviceThumbprintSHA256: keyStore.identityValue.thumbprintSHA256,
            lastTrustedServerUnixSeconds: 2_000_000_005
        )
        let runtime = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: FakeDeletionFence()
        )
        do {
            _ = try runtime.restoreCachedGrant(
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.cache
        } catch {}
        guard cache.value == nil, cache.removals == 1 else { throw TestFailure.cache }
    }

    private static func rollbackServerTimeCannotReviveExpiredGrant(
        configuration: IPadCommercialLicenseConfiguration,
        token: Data,
        keyStore: FakeDeviceKey
    ) throws {
        let cache = FakeGrantCache()
        cache.value = IPadCommercialCachedGrant(
            token: token,
            deviceThumbprintSHA256: keyStore.identityValue.thumbprintSHA256,
            lastTrustedServerUnixSeconds: 2_001_468_806
        )
        let runtime = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: FakeDeletionFence()
        )
        do {
            _ = try runtime.acceptAuthenticatedServerGrant(
                token: token,
                authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_005),
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.cache
        } catch IPadCommercialAccessError.verification {}
        guard cache.value == nil, cache.removals == 1 else { throw TestFailure.cache }
    }

    private static func duplicateGrantHeaderIsRejected(
        configuration: IPadCommercialLicenseConfiguration,
        keyStore: FakeDeviceKey
    ) throws {
        let cache = FakeGrantCache()
        let runtime = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: FakeDeletionFence()
        )
        let header = Data(
            #"{"alg":"ES256","typ":"SC-LICENSE-v1","kid":"test-key-1","kid":"other"}"#.utf8
        ).canonicalBase64URL
        let token = Data("\(header).e30.AA".utf8)
        do {
            _ = try runtime.acceptAuthenticatedServerGrant(
                token: token,
                authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_005),
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.wire
        } catch IPadCommercialAccessError.tokenFormat {}
        guard cache.value == nil, cache.removals == 1 else { throw TestFailure.cache }
    }

    private static func deletionFenceSurvivesRestartAndRemovalFailure(
        configuration: IPadCommercialLicenseConfiguration,
        token: Data,
        keyStore: FakeDeviceKey
    ) throws {
        let cache = FakeGrantCache()
        cache.value = IPadCommercialCachedGrant(
            token: token,
            deviceThumbprintSHA256: keyStore.identityValue.thumbprintSHA256,
            lastTrustedServerUnixSeconds: 2_000_000_005
        )
        let fence = FakeDeletionFence()
        let beforeRestart = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: fence
        )
        guard beforeRestart.persistAccountDeletionFence(.pendingCleanup),
              fence.value == .pendingCleanup else {
            throw TestFailure.cache
        }
        cache.removeSucceeds = false
        guard !beforeRestart.revokeLocalGrant(), cache.value != nil else {
            throw TestFailure.cache
        }

        let restarted = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: fence
        )
        do {
            _ = try restarted.restoreCachedGrant(
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.cache
        } catch IPadCommercialAccessError.accountDeleted {}
        guard cache.value != nil,
              restarted.accountDeletionFenceState() == .pendingCleanup else {
            throw TestFailure.cache
        }

        cache.storeFails = true
        do {
            _ = try restarted.acceptAuthenticatedServerGrant(
                token: token,
                authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_005),
                now: Date(timeIntervalSince1970: 2_000_000_006)
            )
            throw TestFailure.cache
        } catch IPadCommercialAccessError.cache {}
        guard fence.value == .pendingCleanup, fence.clearCalls == 0 else {
            throw TestFailure.cache
        }

        cache.storeFails = false
        cache.removeSucceeds = true
        let renewed = try restarted.acceptAuthenticatedServerGrant(
            token: token,
            authenticatedServerTime: Date(timeIntervalSince1970: 2_000_000_005),
            now: Date(timeIntervalSince1970: 2_000_000_006)
        )
        guard renewed.grant == .supporter, fence.value == nil,
              fence.clearCalls == 1, cache.value != nil else {
            throw TestFailure.cache
        }
        let afterRenewalRestart = IPadCommercialAccessRuntime(
            configuration: configuration,
            keyStore: keyStore,
            cache: cache,
            deletionFence: fence
        )
        guard try afterRenewalRestart.restoreCachedGrant(
            now: Date(timeIntervalSince1970: 2_000_000_006)
        ).grant == .supporter else {
            throw TestFailure.cache
        }
    }

    static func loadVector() throws -> [String: Any] {
        guard CommandLine.arguments.count == 2 else { throw TestFailure.vector }
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let value = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        guard value["audience"] as? String == audience else { throw TestFailure.vector }
        return value
    }

    static func json(_ value: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
    }

    static func data(hex: String) throws -> Data {
        guard hex.count.isMultiple(of: 2) else { throw TestFailure.vector }
        return try Data(stride(from: 0, to: hex.count, by: 2).map { offset in
            let start = hex.index(hex.startIndex, offsetBy: offset)
            let end = hex.index(start, offsetBy: 2)
            guard let byte = UInt8(hex[start..<end], radix: 16) else { throw TestFailure.vector }
            return byte
        })
    }

}

private extension Data {
    var canonicalBase64URL: String {
        base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
