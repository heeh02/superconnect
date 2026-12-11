import Foundation
import SuperconnectCommercialFFI

public enum CommercialGrantValidity: Equatable, Sendable {
    case online
    case offlineGrace
}

public struct VerifiedCommercialGrant: Equatable, Sendable {
    public let grant: CommercialRuntimeGrant
    public let validity: CommercialGrantValidity
    public let issuedAt: Date
    public let expiresAt: Date
    public let offlineGraceUntil: Date
    public let grantVersion: UInt64
    public let effectiveDirectionCapabilities: Set<CommercialDirectionCapability>?

    init(
        grant: CommercialRuntimeGrant,
        validity: CommercialGrantValidity,
        issuedAt: Date,
        expiresAt: Date,
        offlineGraceUntil: Date,
        grantVersion: UInt64,
        effectiveDirectionCapabilities: Set<CommercialDirectionCapability>? = nil
    ) {
        self.grant = grant
        self.validity = validity
        self.issuedAt = issuedAt
        self.expiresAt = expiresAt
        self.offlineGraceUntil = offlineGraceUntil
        self.grantVersion = grantVersion
        self.effectiveDirectionCapabilities = effectiveDirectionCapabilities
    }

    @_spi(CommercialDirectionV2)
    public init(
        sdkVerifiedGrant grant: CommercialRuntimeGrant,
        validity: CommercialGrantValidity,
        issuedAt: Date,
        expiresAt: Date,
        offlineGraceUntil: Date,
        grantVersion: UInt64,
        effectiveDirectionCapabilities: Set<CommercialDirectionCapability>
    ) {
        self.init(
            grant: grant,
            validity: validity,
            issuedAt: issuedAt,
            expiresAt: expiresAt,
            offlineGraceUntil: offlineGraceUntil,
            grantVersion: grantVersion,
            effectiveDirectionCapabilities: effectiveDirectionCapabilities
        )
    }
}

public enum CommercialGrantVerificationError: Error, Equatable {
    case invalidInput
    case rejected(status: UInt32)
}

public struct CommercialGrantVerifier {
    public init() {}

    public func verify(
        token: Data,
        publicKeySEC1: Data,
        issuer: String,
        audience: String,
        deviceKeyThumbprint: Data,
        wallClock: Date = Date(),
        lastTrustedServerTime: Date
    ) throws -> VerifiedCommercialGrant {
        let issuerBytes = Array(issuer.utf8)
        let audienceBytes = Array(audience.utf8)
        guard !token.isEmpty,
              publicKeySEC1.count == 65,
              deviceKeyThumbprint.count == 32,
              !issuerBytes.isEmpty,
              !audienceBytes.isEmpty else {
            throw CommercialGrantVerificationError.invalidInput
        }
        var output = ScCommercialVerifiedGrantV1()
        let status = token.withUnsafeBytes { tokenBytes in
            publicKeySEC1.withUnsafeBytes { keyBytes in
                issuerBytes.withUnsafeBytes { issuerBuffer in
                    audienceBytes.withUnsafeBytes { audienceBuffer in
                        deviceKeyThumbprint.withUnsafeBytes { deviceBytes in
                            sc_commercial_grant_verify_v1(
                                tokenBytes.bindMemory(to: UInt8.self).baseAddress,
                                tokenBytes.count,
                                keyBytes.bindMemory(to: UInt8.self).baseAddress,
                                keyBytes.count,
                                issuerBuffer.baseAddress,
                                issuerBuffer.count,
                                audienceBuffer.baseAddress,
                                audienceBuffer.count,
                                deviceBytes.bindMemory(to: UInt8.self).baseAddress,
                                deviceBytes.count,
                                Self.unixSeconds(wallClock),
                                Self.unixSeconds(lastTrustedServerTime),
                                &output
                            )
                        }
                    }
                }
            }
        }
        guard status == SC_COMMERCIAL_STATUS_OK else {
            throw CommercialGrantVerificationError.rejected(status: status)
        }
        let grant: CommercialRuntimeGrant
        switch output.grant {
        case UInt32(SC_COMMERCIAL_GRANT_SUPPORTER): grant = .supporter
        case UInt32(SC_COMMERCIAL_GRANT_ALL_DEVICE): grant = .allDevice
        default: throw CommercialGrantVerificationError.rejected(status: UInt32(SC_COMMERCIAL_STATUS_GRANT))
        }
        let validity: CommercialGrantValidity
        switch output.validity {
        case UInt32(SC_COMMERCIAL_VALIDITY_ONLINE): validity = .online
        case UInt32(SC_COMMERCIAL_VALIDITY_OFFLINE_GRACE): validity = .offlineGrace
        default: throw CommercialGrantVerificationError.rejected(status: UInt32(SC_COMMERCIAL_STATUS_CLAIM))
        }
        return VerifiedCommercialGrant(
            grant: grant,
            validity: validity,
            issuedAt: Date(timeIntervalSince1970: TimeInterval(output.issued_at_unix_seconds)),
            expiresAt: Date(timeIntervalSince1970: TimeInterval(output.expires_at_unix_seconds)),
            offlineGraceUntil: Date(
                timeIntervalSince1970: TimeInterval(output.offline_grace_until_unix_seconds)
            ),
            grantVersion: output.grant_version,
            effectiveDirectionCapabilities: nil
        )
    }

    private static func unixSeconds(_ date: Date) -> UInt64 {
        UInt64(max(0, date.timeIntervalSince1970.rounded(.down)))
    }
}
