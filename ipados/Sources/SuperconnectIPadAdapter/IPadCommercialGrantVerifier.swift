import Foundation

enum IPadCommercialRuntimeGrant: Equatable {
    case supporter
    case allDevice
}

struct IPadCommercialVerifiedGrant: Equatable {
    let grant: IPadCommercialRuntimeGrant
    let offlineGrace: Bool
    let expiresAt: UInt64
    let graceUntil: UInt64
    let version: UInt64
}

enum IPadCommercialGrantError: Error {
    case invalidInput
    case rejected(UInt32)
}

enum IPadCommercialGrantVerifier {
    static func verify(
        token: Data,
        publicKey: Data,
        issuer: String,
        audience: String,
        deviceThumbprint: Data,
        now: UInt64,
        trustedServerTime: UInt64
    ) throws -> IPadCommercialVerifiedGrant {
        guard !token.isEmpty,
              publicKey.count == 65,
              deviceThumbprint.count == 32 else {
            throw IPadCommercialGrantError.invalidInput
        }
        let issuerBytes = Array(issuer.utf8)
        let audienceBytes = Array(audience.utf8)
        var output = ScCommercialVerifiedGrantV1()
        let status = token.withUnsafeBytes { tokenBytes in
            publicKey.withUnsafeBytes { keyBytes in
                issuerBytes.withUnsafeBytes { issuerBuffer in
                    audienceBytes.withUnsafeBytes { audienceBuffer in
                        deviceThumbprint.withUnsafeBytes { deviceBytes in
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
                                now,
                                trustedServerTime,
                                &output
                            )
                        }
                    }
                }
            }
        }
        guard status == UInt32(SC_COMMERCIAL_STATUS_OK) else {
            throw IPadCommercialGrantError.rejected(status)
        }
        let grant: IPadCommercialRuntimeGrant
        switch output.grant {
        case UInt32(SC_COMMERCIAL_GRANT_SUPPORTER): grant = .supporter
        case UInt32(SC_COMMERCIAL_GRANT_ALL_DEVICE): grant = .allDevice
        default: throw IPadCommercialGrantError.rejected(UInt32(SC_COMMERCIAL_STATUS_GRANT))
        }
        return IPadCommercialVerifiedGrant(
            grant: grant,
            offlineGrace: output.validity == UInt32(SC_COMMERCIAL_VALIDITY_OFFLINE_GRACE),
            expiresAt: output.expires_at_unix_seconds,
            graceUntil: output.offline_grace_until_unix_seconds,
            version: output.grant_version
        )
    }
}
