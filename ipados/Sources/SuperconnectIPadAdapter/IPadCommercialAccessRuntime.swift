import Foundation

enum IPadCommercialAccessError: Error, Equatable {
    case unconfigured
    case tokenFormat
    case unknownKey
    case deviceBinding
    case verification
    case cache
    case accountDeleted
    case deletionFence
}

final class IPadCommercialAccessRuntime {
    private let configuration: IPadCommercialLicenseConfiguration
    private let keyStore: any IPadCommercialDeviceKeyProviding
    private let cache: any IPadCommercialGrantCaching
    private let deletionFence: any IPadCommercialDeletionFencing

    init(
        configuration: IPadCommercialLicenseConfiguration,
        keyStore: any IPadCommercialDeviceKeyProviding = IPadCommercialDeviceKeyStore(),
        cache: any IPadCommercialGrantCaching = IPadCommercialGrantCache(),
        deletionFence: any IPadCommercialDeletionFencing = IPadCommercialDeletionFenceStore()
    ) {
        self.configuration = configuration
        self.keyStore = keyStore
        self.cache = cache
        self.deletionFence = deletionFence
    }

    func restoreCachedGrant(now: Date = Date()) throws -> IPadCommercialVerifiedGrant {
        guard configuration.environment != .unconfigured,
              let issuer = configuration.issuer else {
            throw IPadCommercialAccessError.unconfigured
        }
        do {
            guard try deletionFence.state() == nil else {
                throw IPadCommercialAccessError.accountDeleted
            }
        } catch let error as IPadCommercialAccessError {
            throw error
        } catch {
            throw IPadCommercialAccessError.deletionFence
        }
        let identity = try keyStore.loadOrCreate()
        guard var record = cache.load() else { throw IPadCommercialAccessError.cache }
        defer { record.token.resetBytes(in: 0..<record.token.count) }
        guard record.deviceThumbprintSHA256 == identity.thumbprintSHA256 else {
            _ = cache.remove()
            throw IPadCommercialAccessError.deviceBinding
        }
        do {
            return try verify(
                token: record.token,
                issuer: issuer,
                identity: identity,
                now: now,
                trustedServerSeconds: record.lastTrustedServerUnixSeconds
            )
        } catch {
            _ = cache.remove()
            throw error
        }
    }

    func acceptAuthenticatedServerGrant(
        token: Data,
        authenticatedServerTime: Date,
        now: Date = Date()
    ) throws -> IPadCommercialVerifiedGrant {
        guard configuration.environment != .unconfigured,
              let issuer = configuration.issuer else {
            throw IPadCommercialAccessError.unconfigured
        }
        let identity = try keyStore.loadOrCreate()
        let seconds = authenticatedServerTime.timeIntervalSince1970.rounded(.down)
        guard seconds > 0, seconds < Double(UInt64.max) else {
            throw IPadCommercialAccessError.verification
        }
        var previous = cache.load()
        defer {
            if previous != nil {
                previous!.token.resetBytes(in: 0..<previous!.token.count)
            }
        }
        if let previous,
           previous.deviceThumbprintSHA256 != identity.thumbprintSHA256 {
            _ = cache.remove()
            throw IPadCommercialAccessError.deviceBinding
        }
        let trustedServerSeconds = max(
            UInt64(seconds), previous?.lastTrustedServerUnixSeconds ?? 0
        )
        var tokenCopy = token
        defer { tokenCopy.resetBytes(in: 0..<tokenCopy.count) }
        let verified: IPadCommercialVerifiedGrant
        do {
            verified = try verify(
                token: tokenCopy,
                issuer: issuer,
                identity: identity,
                now: now,
                trustedServerSeconds: trustedServerSeconds
            )
        } catch {
            _ = cache.remove()
            throw error
        }
        do {
            try cache.store(IPadCommercialCachedGrant(
                token: tokenCopy,
                deviceThumbprintSHA256: identity.thumbprintSHA256,
                lastTrustedServerUnixSeconds: trustedServerSeconds
            ))
        } catch {
            _ = cache.remove()
            throw IPadCommercialAccessError.cache
        }
        do {
            try deletionFence.clear()
        } catch {
            _ = cache.remove()
            throw IPadCommercialAccessError.deletionFence
        }
        return verified
    }

    @discardableResult
    func revokeLocalGrant() -> Bool { cache.remove() }

    func persistAccountDeletionFence(_ state: IPadCommercialDeletionFenceState) -> Bool {
        do {
            try deletionFence.persist(state)
            return true
        } catch {
            return false
        }
    }

    func accountDeletionFenceState() -> IPadCommercialDeletionFenceState? {
        do {
            return try deletionFence.state()
        } catch {
            return .pendingCleanup
        }
    }

    func makeDeviceProof(
        for challenge: IPadCommercialDeviceProofChallenge
    ) throws -> IPadCommercialDeviceProofSubmission {
        guard configuration.environment != .unconfigured else {
            throw IPadCommercialDeviceProofError.unconfigured
        }
        guard challenge.audience == configuration.audience else {
            throw IPadCommercialDeviceProofError.audience
        }
        let identity = try keyStore.loadOrCreate()
        var message = try IPadCommercialDeviceProofMessage.make(
            challenge: challenge,
            publicKeySEC1: identity.publicKeySEC1
        )
        defer { message.resetBytes(in: 0..<message.count) }
        let signature = try keyStore.sign(message)
        guard !signature.isEmpty, signature.count <= 80 else {
            throw IPadCommercialDeviceProofError.signature
        }
        return IPadCommercialDeviceProofSubmission(
            challengeID: challenge.id,
            publicKeySEC1: identity.publicKeySEC1,
            signatureDER: signature
        )
    }

    private func verify(
        token: Data,
        issuer: String,
        identity: IPadCommercialDeviceIdentity,
        now: Date,
        trustedServerSeconds: UInt64
    ) throws -> IPadCommercialVerifiedGrant {
        let kid = try keyID(token: token)
        guard let publicKey = configuration.key(id: kid) else {
            throw IPadCommercialAccessError.unknownKey
        }
        let wall = now.timeIntervalSince1970.rounded(.down)
        guard wall >= 0, wall < Double(UInt64.max) else {
            throw IPadCommercialAccessError.verification
        }
        do {
            return try IPadCommercialGrantVerifier.verify(
                token: token,
                publicKey: publicKey,
                issuer: issuer,
                audience: configuration.audience,
                deviceThumbprint: identity.thumbprintSHA256,
                now: UInt64(wall),
                trustedServerTime: trustedServerSeconds
            )
        } catch {
            throw IPadCommercialAccessError.verification
        }
    }

    private func keyID(token: Data) throws -> String {
        guard token.count <= 4_096, let compact = String(data: token, encoding: .utf8) else {
            throw IPadCommercialAccessError.tokenFormat
        }
        let segments = compact.split(separator: ".", omittingEmptySubsequences: false)
        guard segments.count == 3,
              let header = Data(canonicalBase64URL: String(segments[0])),
              let object = IPadCommercialStrictJSON.exactObject(
                  header, maximumBytes: 1_024, keys: ["alg", "typ", "kid"]
              ),
              object["alg"] as? String == "ES256",
              object["typ"] as? String == "SC-LICENSE-v1",
              let kid = object["kid"] as? String,
              !kid.isEmpty, kid.utf8.count <= 128 else {
            throw IPadCommercialAccessError.tokenFormat
        }
        return kid
    }
}

private extension Data {
    init?(canonicalBase64URL value: String) {
        guard !value.isEmpty, !value.contains("=") else { return nil }
        var standard = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        standard.append(String(repeating: "=", count: (4 - standard.count % 4) % 4))
        guard let decoded = Data(base64Encoded: standard),
              decoded.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") == value else { return nil }
        self = decoded
    }
}
