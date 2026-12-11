import Foundation
import Security

protocol MacCommercialAccessFencing: AnyObject {
    func isDeletionSet() throws -> Bool
    func setDeletion() throws
    func clearDeletion() throws
    func isRevocationSet() throws -> Bool
    func setRevocation() throws
    func clearRevocation() throws
}

enum MacCommercialAccessFenceError: Error, Equatable {
    case malformed
    case unavailable(OSStatus)
}

final class MacCommercialAccessFenceKeychainStore: MacCommercialAccessFencing {
    private struct Slot {
        let service: String
        let marker: Data
    }

    private let deletion = Slot(
        service: "com.superconnect.commercial.account-deletion-fence.v1",
        marker: Data("SC-MAC-ACCOUNT-DELETED-v1".utf8)
    )
    private let revocation = Slot(
        service: "com.superconnect.commercial.access-revocation-fence.v1",
        marker: Data("SC-MAC-ACCESS-REVOKED-v1".utf8)
    )

    func isDeletionSet() throws -> Bool { try isSet(deletion) }
    func setDeletion() throws { try set(deletion) }
    func clearDeletion() throws { try clear(deletion) }
    func isRevocationSet() throws -> Bool { try isSet(revocation) }
    func setRevocation() throws { try set(revocation) }
    func clearRevocation() throws { try clear(revocation) }

    private func isSet(_ slot: Slot) throws -> Bool {
        var query = baseQuery(slot)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecItemNotFound:
            return false
        case errSecSuccess:
            guard let data = result as? Data, data == slot.marker else {
                throw MacCommercialAccessFenceError.malformed
            }
            return true
        case let status:
            throw MacCommercialAccessFenceError.unavailable(status)
        }
    }

    private func set(_ slot: Slot) throws {
        var query = baseQuery(slot)
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        query[kSecValueData as String] = slot.marker
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            let update = SecItemUpdate(
                baseQuery(slot) as CFDictionary,
                [kSecValueData as String: slot.marker] as CFDictionary
            )
            guard update == errSecSuccess else {
                throw MacCommercialAccessFenceError.unavailable(update)
            }
            return
        }
        guard status == errSecSuccess else {
            throw MacCommercialAccessFenceError.unavailable(status)
        }
    }

    private func clear(_ slot: Slot) throws {
        let status = SecItemDelete(baseQuery(slot) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw MacCommercialAccessFenceError.unavailable(status)
        }
    }

    private func baseQuery(_ slot: Slot) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: slot.service,
            kSecAttrAccount as String: "com.superconnect.mac",
            kSecUseDataProtectionKeychain as String: true,
        ]
    }
}
