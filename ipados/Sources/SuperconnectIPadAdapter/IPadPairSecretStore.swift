import Foundation
import Security

public enum IPadSecureStoreError: Error, Equatable {
    case invalidValue
    case keychain(OSStatus)
    case conflictingPairSecret
}

/// This-device-only Keychain ownership for the stable Bonjour/session identity and SC-AUTH secret.
/// Peer identifiers are public; only the 32-byte pair secret is credential material.
public final class IPadPairSecretStore: IPadPairSecretStoring, @unchecked Sendable {
    private static let identityService = "com.superconnect.ipad.identity.v1"
    private static let pairService = "com.superconnect.ipad.pair-secret.v1"
    private static let identityAccount = "peer-id"
    private let lock = NSLock()

    public init() {}

    public func stablePeerID() throws -> String {
        try withLock {
            if let existing = try read(service: Self.identityService, account: Self.identityAccount) {
                guard let value = String(data: existing, encoding: .utf8),
                      UUID(uuidString: value)?.uuidString.lowercased() == value else {
                    throw IPadSecureStoreError.invalidValue
                }
                return value
            }
            let created = UUID().uuidString.lowercased()
            try insert(Data(created.utf8), service: Self.identityService,
                       account: Self.identityAccount)
            return created
        }
    }

    public func pairSecret(for peerID: String) throws -> Data? {
        try withLock {
            guard Self.validPeerID(peerID) else { throw IPadSecureStoreError.invalidValue }
            let value = try read(service: Self.pairService, account: peerID)
            guard value == nil || value?.count == Int(SC_AUTH_PAIR_SECRET_BYTES) else {
                throw IPadSecureStoreError.invalidValue
            }
            return value
        }
    }

    /// Insert-only persistence prevents a concurrent or replayed enrollment from replacing trust.
    public func storePairSecretIfAbsent(_ secret: Data, for peerID: String) throws {
        try withLock {
            guard Self.validPeerID(peerID), secret.count == Int(SC_AUTH_PAIR_SECRET_BYTES) else {
                throw IPadSecureStoreError.invalidValue
            }
            if let current = try read(service: Self.pairService, account: peerID) {
                guard current == secret else { throw IPadSecureStoreError.conflictingPairSecret }
                return
            }
            try insert(secret, service: Self.pairService, account: peerID)
        }
    }

    public func forget(peerID: String) throws {
        try withLock {
            guard Self.validPeerID(peerID) else { throw IPadSecureStoreError.invalidValue }
            let status = SecItemDelete(query(service: Self.pairService, account: peerID) as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw IPadSecureStoreError.keychain(status)
            }
        }
    }

    private static func validPeerID(_ value: String) -> Bool {
        let bytes = Array(value.utf8)
        guard !bytes.isEmpty, bytes.count <= Int(SC_AUTH_MAX_PEER_ID_BYTES) else { return false }
        var input = ScAuthPeerIdV1()
        input.struct_size = UInt32(MemoryLayout<ScAuthPeerIdV1>.size)
        input.api_version = UInt32(SC_API_VERSION_V1)
        input.length = UInt32(bytes.count)
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: bytes) }
        return sc_auth_peer_id_validate_v1(&input) == SC_OK
    }

    private func read(service: String, account: String) throws -> Data? {
        var value: CFTypeRef?
        var request = query(service: service, account: account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else {
            throw IPadSecureStoreError.keychain(status)
        }
        return data
    }

    private func insert(_ value: Data, service: String, account: String) throws {
        var request = query(service: service, account: account)
        request[kSecValueData as String] = value
        request[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(request as CFDictionary, nil)
        guard status == errSecSuccess else { throw IPadSecureStoreError.keychain(status) }
    }

    private func query(service: String, account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func withLock<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }
}
