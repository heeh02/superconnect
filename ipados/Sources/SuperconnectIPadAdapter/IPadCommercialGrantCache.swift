import Foundation
import Security

struct IPadCommercialCachedGrant: Codable, Equatable {
    var token: Data
    let deviceThumbprintSHA256: Data
    let lastTrustedServerUnixSeconds: UInt64

    func validated() -> Self? {
        guard !token.isEmpty, token.count <= 4_096,
              deviceThumbprintSHA256.count == 32,
              lastTrustedServerUnixSeconds > 0 else { return nil }
        return self
    }
}

protocol IPadCommercialGrantCaching: AnyObject {
    func load() -> IPadCommercialCachedGrant?
    func store(_ record: IPadCommercialCachedGrant) throws
    @discardableResult func remove() -> Bool
}

enum IPadCommercialDeletionFenceState: UInt8, Equatable, Sendable {
    case pendingCleanup = 1
    case complete = 2
}

protocol IPadCommercialDeletionFencing: AnyObject {
    func state() throws -> IPadCommercialDeletionFenceState?
    func persist(_ state: IPadCommercialDeletionFenceState) throws
    func clear() throws
}

enum IPadCommercialGrantCacheError: Error, Equatable {
    case invalid
    case unavailable(OSStatus)
}

enum IPadCommercialDeletionFenceError: Error, Equatable {
    case invalid
    case unavailable(OSStatus)
}

/// A durable non-secret marker. It carries no account, payment, grant or device fact.
final class IPadCommercialDeletionFenceStore: IPadCommercialDeletionFencing {
    private let service = "com.superconnect.ipad.account-deletion-fence.v1"
    private let account = "com.superconnect.ipad"

    func state() throws -> IPadCommercialDeletionFenceState? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else {
            throw IPadCommercialDeletionFenceError.unavailable(status)
        }
        guard let value = result as? Data, value.count == 1,
              let state = IPadCommercialDeletionFenceState(rawValue: value[0]) else {
            throw IPadCommercialDeletionFenceError.invalid
        }
        return state
    }

    func persist(_ state: IPadCommercialDeletionFenceState) throws {
        let marker = Data([state.rawValue])
        var query = baseQuery()
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = marker
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecSuccess { return }
        guard status == errSecDuplicateItem else {
            throw IPadCommercialDeletionFenceError.unavailable(status)
        }
        let update = SecItemUpdate(
            baseQuery() as CFDictionary,
            [kSecValueData as String: marker] as CFDictionary
        )
        guard update == errSecSuccess else {
            throw IPadCommercialDeletionFenceError.unavailable(update)
        }
    }

    func clear() throws {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw IPadCommercialDeletionFenceError.unavailable(status)
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

final class IPadCommercialGrantCache: IPadCommercialGrantCaching {
    private let service = "com.superconnect.ipad.grant-cache.v1"
    private let account = "com.superconnect.ipad"

    func load() -> IPadCommercialCachedGrant? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let record = try? JSONDecoder().decode(IPadCommercialCachedGrant.self, from: data)
        else { return nil }
        return record.validated()
    }

    func store(_ record: IPadCommercialCachedGrant) throws {
        guard let valid = record.validated() else {
            throw IPadCommercialGrantCacheError.invalid
        }
        let previous = load()
        guard previous == nil || previous?.deviceThumbprintSHA256 == valid.deviceThumbprintSHA256
        else {
            _ = remove()
            throw IPadCommercialGrantCacheError.invalid
        }
        var monotonic = IPadCommercialCachedGrant(
            token: valid.token,
            deviceThumbprintSHA256: valid.deviceThumbprintSHA256,
            lastTrustedServerUnixSeconds: max(
                valid.lastTrustedServerUnixSeconds,
                previous?.lastTrustedServerUnixSeconds ?? 0
            )
        )
        defer { monotonic.token.resetBytes(in: 0..<monotonic.token.count) }
        var data = try JSONEncoder().encode(monotonic)
        defer { data.resetBytes(in: 0..<data.count) }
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
            throw IPadCommercialGrantCacheError.unavailable(status)
        }
    }

    @discardableResult
    func remove() -> Bool {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}
