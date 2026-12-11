import Foundation
import Security

struct MacCommercialCachedGrant: Codable, Equatable {
    let token: Data
    let deviceThumbprintSHA256: Data
    let lastTrustedServerUnixSeconds: UInt64

    func validated() -> Self? {
        guard !token.isEmpty, token.count <= 4096,
              deviceThumbprintSHA256.count == 32,
              lastTrustedServerUnixSeconds > 0 else { return nil }
        return self
    }
}

protocol MacCommercialGrantCaching: AnyObject {
    func load() -> MacCommercialCachedGrant?
    func store(_ record: MacCommercialCachedGrant) throws
    func remove() throws
}

enum MacCommercialGrantCacheError: Error, Equatable {
    case invalid
    case unavailable(OSStatus)
}

final class MacCommercialGrantCache: MacCommercialGrantCaching {
    private let service = "com.superconnect.commercial.grant-cache.v1"
    private let account = "com.superconnect.mac"

    func load() -> MacCommercialCachedGrant? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let record = try? JSONDecoder().decode(MacCommercialCachedGrant.self, from: data)
        else { return nil }
        return record.validated()
    }

    func store(_ record: MacCommercialCachedGrant) throws {
        guard let valid = record.validated() else { throw MacCommercialGrantCacheError.invalid }
        let previous = load()
        let monotonic = MacCommercialCachedGrant(
            token: valid.token,
            deviceThumbprintSHA256: valid.deviceThumbprintSHA256,
            lastTrustedServerUnixSeconds: max(
                valid.lastTrustedServerUnixSeconds,
                previous?.lastTrustedServerUnixSeconds ?? 0
            )
        )
        let data = try JSONEncoder().encode(monotonic)
        let status: OSStatus
        if previous == nil {
            var query = baseQuery()
            query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            query[kSecValueData as String] = data
            status = SecItemAdd(query as CFDictionary, nil)
        } else {
            status = SecItemUpdate(
                baseQuery() as CFDictionary,
                [kSecValueData as String: data] as CFDictionary
            )
        }
        guard status == errSecSuccess else {
            throw MacCommercialGrantCacheError.unavailable(status)
        }
    }

    func remove() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MacCommercialGrantCacheError.unavailable(status)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
