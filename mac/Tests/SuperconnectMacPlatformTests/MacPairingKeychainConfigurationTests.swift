import Security
import XCTest
@testable import SuperconnectMacPlatform

final class MacPairingKeychainConfigurationTests: XCTestCase {
    func testSharedModeRequiresExactConfiguredGroupInRunningSignature() {
        let facts = MacPairingEntitlementFacts(keychainAccessGroups: ["TEAM.allowed"])
        XCTAssertEqual(MacPairingRuntimeFactory.persistenceMode(
            expectedSharedKeychainAccessGroup: "TEAM.missing",
            entitlementFacts: facts
        ), .productIsolated(.sharedKeychainEntitlementUnavailable))
        XCTAssertEqual(MacPairingRuntimeFactory.persistenceMode(
            expectedSharedKeychainAccessGroup: "TEAM.allowed",
            entitlementFacts: facts
        ), .shared(keychainAccessGroup: "TEAM.allowed"))
    }

    func testStandardProductIsolationDoesNotClaimAnAccessGroup() {
        let store = KeychainPairSecretStore(
            service: MacPairingNamespace.isolatedPairSecretService(for: .standard),
            usesDataProtectionKeychain: false
        )
        let query = store.configuration.baseQuery(account: "pad")
        XCTAssertNil(query[kSecAttrAccessGroup as String])
        XCTAssertNil(query[kSecUseDataProtectionKeychain as String])
    }

    func testInternalRootProductIsolationUsesLoginKeychainWithoutAccessGroup() {
        let store = KeychainPairSecretStore(
            service: MacPairingNamespace.isolatedPairSecretService(for: .internalRoot),
            usesDataProtectionKeychain: false
        )
        let query = store.configuration.baseQuery(account: "vivo")
        XCTAssertEqual(
            query[kSecAttrService as String] as? String,
            "com.superconnect.shared.pairing.secret.v1.compat.internal-root"
        )
        XCTAssertNil(query[kSecAttrAccessGroup as String])
        XCTAssertNil(query[kSecUseDataProtectionKeychain as String])
    }

    func testVerifiedSharedConfigurationUsesExactGroupAndDataProtectionKeychain() {
        let group = "TEAMID.com.superconnect.shared"
        let store = KeychainPairSecretStore(accessGroup: group)
        let query = store.configuration.baseQuery(account: "pad")
        XCTAssertEqual(query[kSecAttrAccessGroup as String] as? String, group)
        XCTAssertEqual(query[kSecUseDataProtectionKeychain as String] as? Bool, true)
    }
}
