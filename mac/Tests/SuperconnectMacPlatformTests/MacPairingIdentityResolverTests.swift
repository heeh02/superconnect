import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectMacPlatform

final class MacPairingIdentityResolverTests: XCTestCase {
    func testMissingSharedEntitlementUsesOneStandardProductAlias() throws {
        let store = MemoryIdentityStore()
        let standard = try MacPairingIdentityResolver.resolve(
            product: .standard,
            mode: .productIsolated(.sharedKeychainEntitlementUnavailable),
            identityStore: store,
            legacyIdentity: "standard-legacy",
            generate: { "generated-standard" }
        )

        XCTAssertEqual(standard.identity.rawValue, "standard-legacy")
        XCTAssertEqual(standard.account, "compat.standard")
        XCTAssertTrue(standard.legacyIdentityMatchesSelection)
        XCTAssertEqual(MacPairingNamespace.identityService,
                       "com.superconnect.shared.pairing.identity.v1")
    }

    func testVerifiedSharedEntitlementSelectsOneRootAndKeepsStableIdentity() throws {
        let sharedStore = MemoryIdentityStore()
        let mode = MacPairingPersistenceMode.shared(
            keychainAccessGroup: "TEAMID.com.superconnect.shared"
        )
        let first = try MacPairingIdentityResolver.resolve(
            product: .standard,
            mode: mode,
            identityStore: sharedStore,
            legacyIdentity: "standard-legacy",
            generate: { "generated-standard" }
        )
        let second = try MacPairingIdentityResolver.resolve(
            product: .standard,
            mode: mode,
            identityStore: sharedStore,
            legacyIdentity: "changed-legacy",
            generate: { "generated-second" }
        )

        XCTAssertEqual(first.identity.rawValue, "standard-legacy")
        XCTAssertEqual(second.identity, first.identity)
        XCTAssertEqual(first.account, "root")
        XCTAssertEqual(second.account, "root")
        XCTAssertTrue(first.legacyIdentityMatchesSelection)
        XCTAssertFalse(second.legacyIdentityMatchesSelection)
    }

    func testUpgradeMigrationIsOneShotAndNeverOverwritesStableIdentity() throws {
        let store = MemoryIdentityStore()
        let mode = MacPairingPersistenceMode.productIsolated(.sharedKeychainEntitlementUnavailable)
        let first = try MacPairingIdentityResolver.resolve(
            product: .standard, mode: mode, identityStore: store,
            legacyIdentity: "legacy-stable", generate: { "generated-first" }
        )
        let second = try MacPairingIdentityResolver.resolve(
            product: .standard, mode: mode, identityStore: store,
            legacyIdentity: "legacy-changed", generate: { "generated-second" }
        )

        XCTAssertEqual(first.identity.rawValue, "legacy-stable")
        XCTAssertEqual(second.identity, first.identity)
        XCTAssertEqual(store.insertAttempts, 1)
    }

    func testConcurrentIdentityConflictReloadsWinnerInsteadOfOverwriting() throws {
        let store = MemoryIdentityStore(conflictWinner: "other-process")
        let resolution = try MacPairingIdentityResolver.resolve(
            product: .standard,
            mode: .productIsolated(.sharedKeychainEntitlementUnavailable),
            identityStore: store,
            legacyIdentity: nil,
            generate: { "our-candidate" }
        )

        XCTAssertEqual(resolution.identity.rawValue, "other-process")
        XCTAssertEqual(store.value(for: "compat.standard"), "other-process")
    }

    func testInternalRootUsesAnIndependentProductNamespace() throws {
        let store = MemoryIdentityStore()
        let resolution = try MacPairingIdentityResolver.resolve(
            product: .internalRoot,
            mode: .productIsolated(.sharedKeychainEntitlementUnavailable),
            identityStore: store,
            legacyIdentity: "standard-legacy",
            generate: { "generated-root" }
        )

        XCTAssertEqual(resolution.identity.rawValue, "standard-legacy")
        XCTAssertEqual(resolution.account, "compat.internal-root")
        XCTAssertEqual(
            MacPairingNamespace.isolatedPairSecretService(for: .internalRoot),
            "com.superconnect.shared.pairing.secret.v1.compat.internal-root"
        )
        XCTAssertNotEqual(
            MacPairingNamespace.isolatedPairSecretService(for: .internalRoot),
            MacPairingNamespace.isolatedPairSecretService(for: .standard)
        )
    }
}

private final class MemoryIdentityStore: MacPairingIdentityStoring {
    private var values = [String: String]()
    private let conflictWinner: String?
    private(set) var insertAttempts = 0

    init(conflictWinner: String? = nil) { self.conflictWinner = conflictWinner }

    func value(for account: String) -> String? { values[account] }

    func insertIfAbsent(_ value: String, for account: String) -> MacPairingIdentityWriteResult {
        insertAttempts += 1
        if let existing = values[account] {
            return existing == value ? .unchanged : .conflict
        }
        if let conflictWinner {
            values[account] = conflictWinner
            return .conflict
        }
        values[account] = value
        return .inserted
    }
}
