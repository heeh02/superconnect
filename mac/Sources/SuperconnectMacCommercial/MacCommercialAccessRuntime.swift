import Foundation
@_spi(CommercialDirectionV2) import SuperconnectBaselineEntitlement

public enum MacCommercialAccessError: Error, Equatable {
    case unconfigured
    case tokenFormat
    case unknownKey
    case deviceBinding
    case verification(CommercialGrantVerificationError)
    case cache
    case deleted
    case revoked
    case deletionFence
    case revocationFence
    case revocationCleanup
    case directionUnavailable
}

struct MacCommercialRevocationCleanupResult: Equatable, Sendable {
    let fencePersisted: Bool
    let cacheRemoved: Bool

    var needsRetry: Bool { !fencePersisted || !cacheRemoved }
}

public final class MacCommercialAccessRuntime {
    public let provider: StandardEntitlementProvider
    public var audience: String { configuration.audience }
    public var serviceEndpoints: MacCommercialLicenseServiceEndpoints? {
        configuration.serviceEndpoints
    }
    public var checkoutURL: URL? { configuration.checkoutURL }
    func acceptsRuntimeEnvironment(_ value: String) -> Bool {
        switch configuration.environment {
        case .production: return value == "production"
        case .staging: return value == "sandbox"
        case .unconfigured: return false
        }
    }
    private let configuration: MacCommercialLicenseConfiguration
    private let keyStore: any MacCommercialDeviceKeyProviding
    private let cache: any MacCommercialGrantCaching
    private let fence: any MacCommercialAccessFencing
    private let verifier = CommercialGrantVerifier()

    public convenience init(
        provider: StandardEntitlementProvider,
        bundle: Bundle = .main
    ) throws {
        try self.init(
            provider: provider,
            configuration: MacCommercialLicenseConfiguration.load(bundle: bundle),
            keyStore: MacCommercialDeviceKeyStore(),
            cache: MacCommercialGrantCache()
        )
    }

    init(
        provider: StandardEntitlementProvider,
        configuration: MacCommercialLicenseConfiguration,
        keyStore: any MacCommercialDeviceKeyProviding,
        cache: any MacCommercialGrantCaching,
        fence: any MacCommercialAccessFencing = MacCommercialAccessFenceKeychainStore()
    ) throws {
        self.provider = provider
        self.configuration = configuration
        self.keyStore = keyStore
        self.cache = cache
        self.fence = fence
        if configuration.environment == .unconfigured {
            provider.lock()
        }
    }

    @discardableResult
    public func restoreCachedGrant(now: Date = Date()) throws -> VerifiedCommercialGrant {
        guard configuration.environment != .unconfigured,
              let issuer = configuration.issuer else {
            provider.lock()
            throw MacCommercialAccessError.unconfigured
        }
        let record = try cachedGrantForSDKVerification()
        let identity = try keyStore.loadOrCreate()
        let kid = try Self.keyID(token: record.token)
        guard let publicKey = configuration.key(id: kid) else {
            provider.lock()
            throw MacCommercialAccessError.unknownKey
        }
        do {
            let verified = try verifier.verify(
                token: record.token,
                publicKeySEC1: publicKey,
                issuer: issuer,
                audience: configuration.audience,
                deviceKeyThumbprint: identity.thumbprintSHA256,
                wallClock: now,
                lastTrustedServerTime: Date(
                    timeIntervalSince1970: TimeInterval(record.lastTrustedServerUnixSeconds)
                )
            )
            provider.accept(verified)
            return verified
        } catch let error as CommercialGrantVerificationError {
            provider.lock()
            throw MacCommercialAccessError.verification(error)
        }
    }

    /// Loads only the native-owned cache envelope after rechecking deletion, revocation and the
    /// persisted P-256 device binding. SDK 1.3 must still verify the token through its v2 C ABI.
    func cachedGrantForSDKVerification() throws -> MacCommercialCachedGrant {
        guard configuration.environment != .unconfigured else {
            provider.lock()
            throw MacCommercialAccessError.unconfigured
        }
        let deletionSet: Bool
        do { deletionSet = try fence.isDeletionSet() } catch {
            provider.lock()
            throw MacCommercialAccessError.deletionFence
        }
        guard !deletionSet else {
            provider.lock()
            throw MacCommercialAccessError.deleted
        }
        let revocationSet: Bool
        do { revocationSet = try fence.isRevocationSet() } catch {
            provider.lock()
            throw MacCommercialAccessError.revocationFence
        }
        guard !revocationSet else {
            provider.lock()
            throw MacCommercialAccessError.revoked
        }
        let identity = try keyStore.loadOrCreate()
        guard let record = cache.load() else {
            provider.lock()
            throw MacCommercialAccessError.cache
        }
        guard record.deviceThumbprintSHA256 == identity.thumbprintSHA256 else {
            do { try cache.remove() } catch {
                provider.lock()
                throw MacCommercialAccessError.cache
            }
            provider.lock()
            throw MacCommercialAccessError.deviceBinding
        }
        return record
    }

    @discardableResult
    func acceptSDKVerifiedDirectionGrant(
        token: Data,
        verified: MacCommercialVerifiedLicenseV2,
        authenticatedServerTime: Date
    ) throws -> VerifiedCommercialGrant {
        guard configuration.environment != .unconfigured else {
            provider.lock()
            throw MacCommercialAccessError.unconfigured
        }
        let grant = try directionGrant(from: verified)
        let identity = try keyStore.loadOrCreate()
        let serverSeconds = UInt64(max(
            0, authenticatedServerTime.timeIntervalSince1970.rounded(.down)
        ))
        do {
            try cache.store(MacCommercialCachedGrant(
                token: token,
                deviceThumbprintSHA256: identity.thumbprintSHA256,
                lastTrustedServerUnixSeconds: serverSeconds
            ))
        } catch {
            provider.lock()
            throw MacCommercialAccessError.cache
        }
        do {
            try fence.clearDeletion()
        } catch {
            provider.lock()
            throw MacCommercialAccessError.deletionFence
        }
        do {
            try fence.clearRevocation()
        } catch {
            provider.lock()
            throw MacCommercialAccessError.revocationFence
        }
        provider.accept(grant)
        return grant
    }

    @discardableResult
    func acceptSDKReverifiedCachedDirectionGrant(
        record: MacCommercialCachedGrant,
        verified: MacCommercialVerifiedLicenseV2
    ) throws -> VerifiedCommercialGrant {
        let current = try cachedGrantForSDKVerification()
        guard current == record else {
            provider.lock()
            throw MacCommercialAccessError.cache
        }
        let grant = try directionGrant(from: verified)
        provider.accept(grant)
        return grant
    }

    @discardableResult
    public func acceptAuthenticatedServerGrant(
        token: Data,
        authenticatedServerTime: Date,
        now: Date = Date()
    ) throws -> VerifiedCommercialGrant {
        guard configuration.environment != .unconfigured,
              let issuer = configuration.issuer else {
            provider.lock()
            throw MacCommercialAccessError.unconfigured
        }
        let identity = try keyStore.loadOrCreate()
        let kid = try Self.keyID(token: token)
        guard let publicKey = configuration.key(id: kid) else {
            provider.lock()
            throw MacCommercialAccessError.unknownKey
        }
        do {
            let verified = try verifier.verify(
                token: token,
                publicKeySEC1: publicKey,
                issuer: issuer,
                audience: configuration.audience,
                deviceKeyThumbprint: identity.thumbprintSHA256,
                wallClock: now,
                lastTrustedServerTime: authenticatedServerTime
            )
            let serverSeconds = UInt64(max(
                0, authenticatedServerTime.timeIntervalSince1970.rounded(.down)
            ))
            do {
                try cache.store(MacCommercialCachedGrant(
                    token: token,
                    deviceThumbprintSHA256: identity.thumbprintSHA256,
                    lastTrustedServerUnixSeconds: serverSeconds
                ))
            } catch {
                provider.lock()
                throw MacCommercialAccessError.cache
            }
            do {
                try fence.clearDeletion()
            } catch {
                provider.lock()
                throw MacCommercialAccessError.deletionFence
            }
            do {
                try fence.clearRevocation()
            } catch {
                provider.lock()
                throw MacCommercialAccessError.revocationFence
            }
            provider.accept(verified)
            return verified
        } catch let error as CommercialGrantVerificationError {
            provider.lock()
            throw MacCommercialAccessError.verification(error)
        }
    }

    /// Applies the durable local half of an explicitly completed account deletion. Callers must
    /// already have the versioned Runtime terminal tuple (or the legacy authenticated 204); an
    /// ordinary revocation/refund/sign-out must use `lockAndRemoveLocalGrant()` instead.
    public func completeExplicitAccountDeletion() throws {
        provider.lock()
        let fencePersisted: Bool
        do { try fence.setDeletion(); fencePersisted = true } catch { fencePersisted = false }
        let cacheRemoved: Bool
        do { try cache.remove(); cacheRemoved = true } catch { cacheRemoved = false }
        guard fencePersisted else { throw MacCommercialAccessError.deletionFence }
        guard cacheRemoved else { throw MacCommercialAccessError.cache }
    }

    /// Locks immediately, persists the distinct revocation fence, then removes the local grant.
    /// Refund, general revocation and sign-out cannot masquerade as account deletion, and a cache
    /// removal failure cannot resurrect the prior grant after restart.
    @discardableResult
    func lockAndRemoveLocalGrant() throws -> MacCommercialRevocationCleanupResult {
        provider.lock()
        let fencePersisted: Bool
        do { try fence.setRevocation(); fencePersisted = true } catch { fencePersisted = false }
        let cacheRemoved: Bool
        do { try cache.remove(); cacheRemoved = true } catch { cacheRemoved = false }
        guard fencePersisted || cacheRemoved else {
            throw MacCommercialAccessError.revocationCleanup
        }
        return MacCommercialRevocationCleanupResult(
            fencePersisted: fencePersisted,
            cacheRemoved: cacheRemoved
        )
    }

    /// Compatibility entry point for the legacy authenticated-delete service. Its only caller
    /// reaches this method after the canonical 204 response, so the durable fence remains valid.
    public func revokeLocalGrant() throws {
        try completeExplicitAccountDeletion()
    }

    public func makeDeviceProof(
        for challenge: MacCommercialDeviceProofChallenge
    ) throws -> MacCommercialDeviceProofSubmission {
        guard configuration.environment != .unconfigured else {
            throw MacCommercialDeviceProofError.unconfigured
        }
        guard challenge.audience == configuration.audience else {
            throw MacCommercialDeviceProofError.audience
        }
        let identity = try keyStore.loadOrCreate()
        let message = try MacCommercialDeviceProofMessage.make(
            challenge: challenge,
            publicKeySEC1: identity.publicKeySEC1
        )
        let signature = try keyStore.sign(message)
        guard !signature.isEmpty, signature.count <= 80 else {
            throw MacCommercialDeviceProofError.signature
        }
        return MacCommercialDeviceProofSubmission(
            challengeID: challenge.id,
            publicKeySEC1: identity.publicKeySEC1,
            signatureDER: signature
        )
    }

    private static func keyID(token: Data) throws -> String {
        guard token.count <= 4096,
              let compact = String(data: token, encoding: .utf8) else {
            throw MacCommercialAccessError.tokenFormat
        }
        let segments = compact.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              let header = Data(base64URLSegment: String(segments[0])),
              let object = try? JSONSerialization.jsonObject(with: header) as? [String: Any],
              let kid = object["kid"] as? String,
              !kid.isEmpty,
              kid.utf8.count <= 128 else {
            throw MacCommercialAccessError.tokenFormat
        }
        return kid
    }

    private func directionGrant(
        from verified: MacCommercialVerifiedLicenseV2
    ) throws -> VerifiedCommercialGrant {
        guard !verified.effectiveDirections.isEmpty else {
            provider.lock()
            throw MacCommercialAccessError.directionUnavailable
        }
        let validity: CommercialGrantValidity = verified.validity == .online
            ? .online : .offlineGrace
        return VerifiedCommercialGrant(
            sdkVerifiedGrant: verified.grant,
            validity: validity,
            issuedAt: Date(timeIntervalSince1970: TimeInterval(verified.issuedAt)),
            expiresAt: Date(timeIntervalSince1970: TimeInterval(verified.validUntil)),
            offlineGraceUntil: Date(timeIntervalSince1970: TimeInterval(verified.offlineUntil)),
            grantVersion: verified.entitlementVersion,
            effectiveDirectionCapabilities: verified.effectiveDirections
        )
    }
}

private extension Data {
    init?(base64URLSegment value: String) {
        guard !value.isEmpty, !value.contains("=") else { return nil }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        self.init(base64Encoded: standard, options: [])
    }
}
