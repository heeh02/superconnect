import Foundation

protocol MacCommercialRuntimeWorking: AnyObject, Sendable {
    func restart() throws
    func advance(command: MacCommercialRuntimeCommand) throws -> MacCommercialRuntimeOutcome
    func verifyCachedLicenseV2(
        token: Data,
        wallClockUnixSeconds: UInt64,
        lastTrustedServerUnixSeconds: UInt64
    ) throws -> MacCommercialVerifiedLicenseV2
}

extension MacCommercialRuntimeWorking {
    func verifyCachedLicenseV2(
        token _: Data,
        wallClockUnixSeconds _: UInt64,
        lastTrustedServerUnixSeconds _: UInt64
    ) throws -> MacCommercialVerifiedLicenseV2 {
        throw MacCommercialRuntimeError.sdkUnavailable
    }
}

#if SC_COMMERCIAL_RUNTIME_SDK
import SuperconnectCommercialRuntimeFFI

final class MacCommercialRuntimeNativeWorker: MacCommercialRuntimeWorking, @unchecked Sendable {
    private var client: OpaquePointer?
    private let configuration: Data
    private let keyStore: MacCommercialDeviceKeyStore
    private let identity: MacCommercialDeviceIdentity
    private let expectedAudience: String

    init(
        configuration: Data,
        keyStore: MacCommercialDeviceKeyStore,
        identity: MacCommercialDeviceIdentity,
        expectedAudience: String
    ) throws {
        self.configuration = configuration
        self.keyStore = keyStore
        self.identity = identity
        self.expectedAudience = expectedAudience
        try createClient()
    }

    private func createClient() throws {
        guard sc_commercial_sdk_abi_version_v1() == 1 else {
            throw MacCommercialRuntimeError.sdkUnavailable
        }
        var handle: OpaquePointer?
        let status = configuration.withUnsafeBytes { bytes in
            sc_commercial_client_create_v1(
                bytes.bindMemory(to: UInt8.self).baseAddress,
                bytes.count,
                &handle
            )
        }
        guard status == SC_COMMERCIAL_OK, let handle else {
            throw MacCommercialRuntimeError.sdkStatus(status)
        }
        client = handle
    }

    func restart() throws {
        if let client {
            sc_commercial_client_destroy_v1(client)
            self.client = nil
        }
        try createClient()
    }

    deinit {
        if let client { sc_commercial_client_destroy_v1(client) }
    }

    func advance(command: MacCommercialRuntimeCommand) throws -> MacCommercialRuntimeOutcome {
        guard let client else { throw MacCommercialRuntimeError.sdkUnavailable }
        var outcome = try perform(client: client, command: command)
        for _ in 0..<4 {
            guard case let .signDeviceChallenge(
                challengeID, payloadBase64URL, expiresAt
            ) = outcome.nextAction else {
                return outcome
            }
            guard expiresAt > Self.nowUnixSeconds() else {
                throw MacCommercialRuntimeError.invalidOutcome
            }
            let signingMessage = try Self.signingMessage(
                payloadBase64URL: payloadBase64URL,
                expectedAudience: expectedAudience,
                publicKeySEC1: identity.publicKeySEC1
            )
            let signature = try keyStore.sign(signingMessage)
            guard !signature.isEmpty, signature.count <= 80 else {
                throw MacCommercialRuntimeError.invalidOutcome
            }
            let publicKey = identity.publicKeySEC1.scBase64URL
            let signatureBase64URL = signature.scBase64URL
            let status = challengeID.withCString { challengeBytes in
                publicKey.withCString { publicBytes in
                    signatureBase64URL.withCString { signatureBytes in
                        sc_commercial_client_accept_device_proof_v1(
                            client,
                            challengeBytes,
                            challengeID.utf8.count,
                            publicBytes,
                            publicKey.utf8.count,
                            signatureBytes,
                            signatureBase64URL.utf8.count
                        )
                    }
                }
            }
            guard status == SC_COMMERCIAL_OK else {
                throw MacCommercialRuntimeError.sdkStatus(status)
            }
            outcome = try perform(client: client, command: command)
        }
        throw MacCommercialRuntimeError.invalidOutcome
    }

    func verifyCachedLicenseV2(
        token: Data,
        wallClockUnixSeconds: UInt64,
        lastTrustedServerUnixSeconds: UInt64
    ) throws -> MacCommercialVerifiedLicenseV2 {
        guard let client, !token.isEmpty, token.count <= 4096,
              wallClockUnixSeconds > 0, lastTrustedServerUnixSeconds > 0 else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        var bytes = ScCommercialBytesV1(data: nil, len: 0, capacity: 0)
        let status = token.withUnsafeBytes { tokenBytes in
            sc_commercial_client_verify_cached_license_v2(
                client,
                tokenBytes.bindMemory(to: UInt8.self).baseAddress,
                tokenBytes.count,
                wallClockUnixSeconds,
                lastTrustedServerUnixSeconds,
                &bytes
            )
        }
        guard status == SC_COMMERCIAL_OK else {
            sc_commercial_bytes_free_v1(&bytes)
            throw MacCommercialRuntimeError.sdkStatus(status)
        }
        defer { sc_commercial_bytes_free_v1(&bytes) }
        guard let data = bytes.data, bytes.len > 0, bytes.len <= 64 * 1024 else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        return try JSONDecoder().decode(
            MacCommercialVerifiedLicenseV2.self,
            from: Data(bytes: data, count: bytes.len)
        )
    }

    private static func nowUnixSeconds() -> UInt64 {
        UInt64(max(0, Date().timeIntervalSince1970.rounded(.down)))
    }

    static func signingMessage(
        payloadBase64URL: String,
        expectedAudience: String,
        publicKeySEC1: Data
    ) throws -> Data {
        var bytes = ScCommercialBytesV1(data: nil, len: 0, capacity: 0)
        let status = payloadBase64URL.withCString { payloadBytes in
            expectedAudience.withCString { audienceBytes in
                publicKeySEC1.withUnsafeBytes { publicKeyBytes in
                    sc_commercial_device_proof_signing_message_v1(
                        payloadBytes,
                        payloadBase64URL.utf8.count,
                        audienceBytes,
                        expectedAudience.utf8.count,
                        publicKeyBytes.bindMemory(to: UInt8.self).baseAddress,
                        publicKeyBytes.count,
                        &bytes
                    )
                }
            }
        }
        guard status == SC_COMMERCIAL_OK else {
            sc_commercial_bytes_free_v1(&bytes)
            throw MacCommercialRuntimeError.sdkStatus(status)
        }
        defer { sc_commercial_bytes_free_v1(&bytes) }
        guard let data = bytes.data, bytes.len > 0 else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        return Data(bytes: data, count: bytes.len)
    }

    private func perform(
        client: OpaquePointer,
        command: MacCommercialRuntimeCommand
    ) throws -> MacCommercialRuntimeOutcome {
        var bytes = ScCommercialBytesV1(data: nil, len: 0, capacity: 0)
        let status = sc_commercial_client_perform_v1(client, command.rawValue, &bytes)
        guard status == SC_COMMERCIAL_OK else {
            throw MacCommercialRuntimeError.sdkStatus(status)
        }
        defer { sc_commercial_bytes_free_v1(&bytes) }
        guard let data = bytes.data, bytes.len > 0 else {
            throw MacCommercialRuntimeError.invalidOutcome
        }
        return try JSONDecoder().decode(
            MacCommercialRuntimeOutcome.self,
            from: Data(bytes: data, count: bytes.len)
        )
    }
}
#endif
