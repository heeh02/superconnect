import Foundation
import Security
import SuperconnectCore

public struct MacPairingEntitlementFacts: Equatable, Sendable {
    public let keychainAccessGroups: Set<String>

    public init(keychainAccessGroups: Set<String>) {
        self.keychainAccessGroups = keychainAccessGroups
    }

    public static func currentProcess() -> Self {
        guard let task = SecTaskCreateFromSelf(nil),
              let value = SecTaskCopyValueForEntitlement(
                task, "keychain-access-groups" as CFString, nil
              ) as? [String]
        else { return .init(keychainAccessGroups: []) }
        return .init(keychainAccessGroups: Set(value))
    }
}

public struct MacPairingRuntimeContext {
    public let localIdentity: PortableSessionIdentity
    public let pairSecretStore: any PairSecretStore
    public let removePairSecret: (String) -> Bool
    public let persistenceMode: MacPairingPersistenceMode

    public init(
        localIdentity: PortableSessionIdentity,
        pairSecretStore: any PairSecretStore,
        removePairSecret: @escaping (String) -> Bool = { _ in false },
        persistenceMode: MacPairingPersistenceMode
    ) {
        self.localIdentity = localIdentity
        self.pairSecretStore = pairSecretStore
        self.removePairSecret = removePairSecret
        self.persistenceMode = persistenceMode
    }
}

public enum MacPairingRuntimeFactory {
    /// The expected group must be the exact group embedded in the running signature. Merely sharing
    /// a certificate or TeamIdentifier is insufficient and therefore never enables shared mode.
    public static func make(
        product: MacPairingProduct,
        expectedSharedKeychainAccessGroup: String? = Bundle.main.object(
            forInfoDictionaryKey: "SuperconnectSharedKeychainAccessGroup"
        ) as? String,
        entitlementFacts: MacPairingEntitlementFacts = .currentProcess(),
        legacyDefaults: UserDefaults = .standard,
        generateIdentity: () -> String = { UUID().uuidString }
    ) throws -> MacPairingRuntimeContext {
        let mode = persistenceMode(
            expectedSharedKeychainAccessGroup: expectedSharedKeychainAccessGroup,
            entitlementFacts: entitlementFacts
        )
        let accessGroup: String?
        switch mode {
        case .shared(let group): accessGroup = group
        case .productIsolated: accessGroup = nil
        }

        let legacyIdentity = legacyDefaults.string(
            forKey: MacPairingNamespace.legacyIdentityDefaultsKey
        )
        let identityStore: any MacPairingIdentityStoring
        if case .shared = mode {
            identityStore = MacKeychainIdentityStore(
                service: MacPairingNamespace.identityService,
                accessGroup: accessGroup
            )
        } else {
            identityStore = UserDefaultsMacPairingIdentityStore(defaults: legacyDefaults)
        }
        let resolution = try MacPairingIdentityResolver.resolve(
            product: product,
            mode: mode,
            identityStore: identityStore,
            legacyIdentity: legacyIdentity,
            generate: generateIdentity
        )
        let primaryService: String
        let usesDataProtectionKeychain: Bool
        if case .shared = mode {
            primaryService = MacPairingNamespace.pairSecretService
            usesDataProtectionKeychain = true
        } else {
            primaryService = MacPairingNamespace.isolatedPairSecretService(for: product)
            usesDataProtectionKeychain = false
        }
        let primary = KeychainPairSecretStore(
            service: primaryService,
            accessGroup: accessGroup,
            usesDataProtectionKeychain: usesDataProtectionKeychain
        )
        // Historical items carried no local-identity provenance. Re-labelling one under the new
        // identity could recreate the exact proof mismatch, so they are intentionally not imported;
        // the first post-upgrade pairing remains an explicit user action.
        return MacPairingRuntimeContext(
            localIdentity: resolution.identity,
            pairSecretStore: primary,
            removePairSecret: { primary.removeAndConfirm(for: $0) },
            persistenceMode: mode
        )
    }

    static func persistenceMode(
        expectedSharedKeychainAccessGroup: String?,
        entitlementFacts: MacPairingEntitlementFacts
    ) -> MacPairingPersistenceMode {
        guard let expectedSharedKeychainAccessGroup,
              !expectedSharedKeychainAccessGroup.isEmpty,
              entitlementFacts.keychainAccessGroups.contains(expectedSharedKeychainAccessGroup)
        else { return .productIsolated(.sharedKeychainEntitlementUnavailable) }
        return .shared(keychainAccessGroup: expectedSharedKeychainAccessGroup)
    }
}
