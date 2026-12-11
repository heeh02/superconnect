import Foundation
import Security
import SuperconnectCore

struct MacKeychainConfiguration: Equatable, Sendable {
    let service: String
    let accessGroup: String?
    let usesDataProtectionKeychain: Bool

    func baseQuery(account: String) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if usesDataProtectionKeychain {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// Generic-password store. Shared mode enables Data Protection Keychain and an access group only
/// after the running signature proves it owns that exact entitlement.
public final class KeychainPairSecretStore: PairSecretStore {
    let configuration: MacKeychainConfiguration

    public init(
        service: String = MacPairingNamespace.pairSecretService,
        accessGroup: String? = nil,
        usesDataProtectionKeychain: Bool = true
    ) {
        configuration = MacKeychainConfiguration(
            service: service,
            accessGroup: accessGroup,
            usesDataProtectionKeychain: usesDataProtectionKeychain
        )
    }

    public func secret(for peerId: String) -> Data? {
        readData(configuration: configuration, account: peerId)
    }

    public func storeIfAbsent(_ secret: Data, for peerId: String) -> PairSecretStoreWriteResult {
        guard secret.count == 32 else { return .unavailable }
        if let known = self.secret(for: peerId) {
            return known == secret ? .unchanged : .conflict
        }
        var query = configuration.baseQuery(account: peerId)
        query[kSecValueData as String] = secret
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch SecItemAdd(query as CFDictionary, nil) {
        case errSecSuccess: return .inserted
        case errSecDuplicateItem:
            guard let winner = self.secret(for: peerId) else { return .unavailable }
            return winner == secret ? .unchanged : .conflict
        default: return .unavailable
        }
    }

    public func remove(for peerId: String) {
        _ = removeAndConfirm(for: peerId)
    }

    /// Product-facing deletion needs the Keychain status rather than inferring success from a
    /// subsequent nil read, which can also mean that the secure store is temporarily unavailable.
    public func removeAndConfirm(for peerId: String) -> Bool {
        SecItemDelete(configuration.baseQuery(account: peerId) as CFDictionary) == errSecSuccess
    }
}

final class MacKeychainIdentityStore: MacPairingIdentityStoring {
    private let configuration: MacKeychainConfiguration

    init(service: String, accessGroup: String?) {
        configuration = MacKeychainConfiguration(
            service: service,
            accessGroup: accessGroup,
            usesDataProtectionKeychain: true
        )
    }

    func value(for account: String) -> String? {
        guard let data = readData(configuration: configuration, account: account) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func insertIfAbsent(_ value: String, for account: String) -> MacPairingIdentityWriteResult {
        if let known = self.value(for: account) {
            return known == value ? .unchanged : .conflict
        }
        guard let data = value.data(using: .utf8) else { return .unavailable }
        var query = configuration.baseQuery(account: account)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        switch SecItemAdd(query as CFDictionary, nil) {
        case errSecSuccess: return .inserted
        case errSecDuplicateItem:
            guard let winner = self.value(for: account) else { return .unavailable }
            return winner == value ? .unchanged : .conflict
        default: return .unavailable
        }
    }
}

private func readData(
    configuration: MacKeychainConfiguration,
    account: String
) -> Data? {
    var query = configuration.baseQuery(account: account)
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess else { return nil }
    return result as? Data
}
