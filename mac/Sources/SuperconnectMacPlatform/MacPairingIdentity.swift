import Foundation
import SuperconnectCore

public enum MacPairingProduct: String, CaseIterable, Sendable {
    case standard
    case commandLine = "command-line"
    case internalRoot = "internal-root"
}

public enum MacPairingIsolationReason: Equatable, Sendable {
    case sharedKeychainEntitlementUnavailable
}

public enum MacPairingPersistenceMode: Equatable, Sendable {
    case shared(keychainAccessGroup: String)
    case productIsolated(MacPairingIsolationReason)
}

public enum MacPairingNamespace {
    public static let identityService = "com.superconnect.shared.pairing.identity.v1"
    public static let pairSecretService = "com.superconnect.shared.pairing.secret.v1"
    public static let legacyIdentityDefaultsKey = "com.superconnect.peerId"

    public static func isolatedPairSecretService(for product: MacPairingProduct) -> String {
        "\(pairSecretService).compat.\(product.rawValue)"
    }

}

final class UserDefaultsMacPairingIdentityStore: MacPairingIdentityStoring {
    private let defaults: UserDefaults
    private let namespace: String

    init(defaults: UserDefaults, namespace: String = MacPairingNamespace.identityService) {
        self.defaults = defaults
        self.namespace = namespace
    }

    func value(for account: String) -> String? {
        defaults.string(forKey: key(account))
    }

    func insertIfAbsent(_ value: String, for account: String) -> MacPairingIdentityWriteResult {
        let key = key(account)
        if let known = defaults.string(forKey: key) {
            return known == value ? .unchanged : .conflict
        }
        defaults.set(value, forKey: key)
        guard let winner = defaults.string(forKey: key) else { return .unavailable }
        return winner == value ? .inserted : .conflict
    }

    private func key(_ account: String) -> String { "\(namespace).\(account)" }
}

public enum MacPairingIdentityWriteResult: Equatable, Sendable {
    case inserted
    case unchanged
    case conflict
    case unavailable
}

public protocol MacPairingIdentityStoring: AnyObject {
    func value(for account: String) -> String?
    func insertIfAbsent(_ value: String, for account: String) -> MacPairingIdentityWriteResult
}

public struct MacPairingIdentityResolution: Sendable {
    public let identity: PortableSessionIdentity
    public let account: String
    public let mode: MacPairingPersistenceMode
    public let legacyIdentityMatchesSelection: Bool
}

public enum MacPairingIdentityError: Error, Equatable, Sendable {
    case invalidStoredIdentity
    case invalidGeneratedIdentity
    case secureStoreUnavailable
    case concurrentWinnerUnavailable
}

public enum MacPairingIdentityResolver {
    public static func resolve(
        product: MacPairingProduct,
        mode: MacPairingPersistenceMode,
        identityStore: any MacPairingIdentityStoring,
        legacyIdentity: String?,
        generate: () -> String = { UUID().uuidString }
    ) throws -> MacPairingIdentityResolution {
        let account = account(for: product, mode: mode)
        if let stored = identityStore.value(for: account) {
            let identity: PortableSessionIdentity
            do { identity = try PortableSessionIdentity(stored) }
            catch { throw MacPairingIdentityError.invalidStoredIdentity }
            return resolution(
                identity: identity, account: account, mode: mode,
                legacyIdentity: legacyIdentity
            )
        }

        let candidateValue: String
        if let legacyIdentity, (try? PortableSessionIdentity(legacyIdentity)) != nil {
            candidateValue = legacyIdentity
        } else {
            candidateValue = generate()
        }
        let candidate: PortableSessionIdentity
        do { candidate = try PortableSessionIdentity(candidateValue) }
        catch { throw MacPairingIdentityError.invalidGeneratedIdentity }

        switch identityStore.insertIfAbsent(candidate.rawValue, for: account) {
        case .inserted, .unchanged:
            return resolution(
                identity: candidate, account: account, mode: mode,
                legacyIdentity: legacyIdentity
            )
        case .conflict:
            guard let winner = identityStore.value(for: account) else {
                throw MacPairingIdentityError.concurrentWinnerUnavailable
            }
            let identity: PortableSessionIdentity
            do { identity = try PortableSessionIdentity(winner) }
            catch { throw MacPairingIdentityError.invalidStoredIdentity }
            return resolution(
                identity: identity, account: account, mode: mode,
                legacyIdentity: legacyIdentity
            )
        case .unavailable:
            throw MacPairingIdentityError.secureStoreUnavailable
        }
    }

    private static func account(
        for product: MacPairingProduct,
        mode: MacPairingPersistenceMode
    ) -> String {
        switch mode {
        case .shared: return "root"
        case .productIsolated: return "compat.\(product.rawValue)"
        }
    }

    private static func resolution(
        identity: PortableSessionIdentity,
        account: String,
        mode: MacPairingPersistenceMode,
        legacyIdentity: String?
    ) -> MacPairingIdentityResolution {
        MacPairingIdentityResolution(
            identity: identity,
            account: account,
            mode: mode,
            legacyIdentityMatchesSelection: legacyIdentity == identity.rawValue
        )
    }
}
