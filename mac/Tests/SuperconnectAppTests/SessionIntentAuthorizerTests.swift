import XCTest
import SuperconnectBaselineEntitlement
import SuperconnectCore
import SuperconnectMacPlatform
@testable import superconnect_app_standard

final class SessionIntentAuthorizerTests: XCTestCase {
    func testStandardAuthorizesSourceModesInputAndUdp() throws {
        let authorizer = SessionIntentAuthorizer(entitlements: .standard)
        for mode in [ProjectionMode.extend, .mirror, .primary] {
            XCTAssertNoThrow(try authorizer.authorize(.init(mode: mode)))
        }
        XCTAssertNoThrow(try authorizer.authorize(.init(inputPolicy: .remoteControl)))
        XCTAssertNoThrow(try authorizer.authorize(.init(transportProfile: .udpV2)))
    }

    func testStandardV1RejectsUnshippedReverseRole() {
        XCTAssertThrowsError(try SessionIntentAuthorizer(entitlements: .standard).authorize(
            .init(localRole: .sink, mode: .mirror)
        )) { XCTAssertEqual($0 as? ProjectionAuthorizationError, .localRole(.sink)) }
    }

    func testForgedSupporterSymmetricFlagCannotAuthorizeSinkRole() {
        let forged = Entitlements(
            commercialGrant: .supporter,
            castingAuthorized: true,
            mirrorDisplay: true,
            lowLatency: true,
            symmetricRoles: true,
            primaryDisplay: true
        )
        let authorizer = SessionIntentAuthorizer(entitlements: forged)

        XCTAssertFalse(authorizer.capabilities.localRoles.contains(.sink))
        XCTAssertThrowsError(try authorizer.authorize(
            .init(localRole: .sink, mode: .mirror)
        )) { XCTAssertEqual($0 as? ProjectionAuthorizationError, .localRole(.sink)) }
    }

    func testLockedCommercialStateRejectsEveryCastingIntent() {
        XCTAssertThrowsError(try SessionIntentAuthorizer(entitlements: .locked).authorize(
            .init()
        )) { XCTAssertEqual($0 as? ProjectionAuthorizationError, .commercialAccess) }
    }

    func testAllDeviceGrantAuthorizesSinkRoleAtTheProductBoundary() {
        XCTAssertNoThrow(try SessionIntentAuthorizer(entitlements: .allDevice).authorize(
            .init(localRole: .sink, mode: .mirror)
        ))
    }

    func testRestrictedInjectedCapabilitiesFailClosed() {
        let restricted = Entitlements(
            commercialGrant: .supporter,
            castingAuthorized: true,
            mirrorDisplay: false,
            lowLatency: false,
            symmetricRoles: false,
            primaryDisplay: false
        )
        let authorizer = SessionIntentAuthorizer(entitlements: restricted)
        XCTAssertThrowsError(try authorizer.authorize(.init(mode: .mirror)))
        XCTAssertThrowsError(try authorizer.authorize(.init(mode: .primary)))
        XCTAssertThrowsError(try authorizer.authorize(.init(transportProfile: .udpV2)))
    }

    func testSignedV2DirectionRequiresExactPeerPlatformAndComplementaryRoles() {
        let signed = Entitlements(
            commercialGrant: .supporter,
            castingAuthorized: true,
            mirrorDisplay: true,
            lowLatency: true,
            symmetricRoles: false,
            primaryDisplay: true,
            effectiveDirectionCapabilities: [.macOSToAndroid]
        )
        let admission = MacCommercialDirectionAdmission(
            entitlements: signed,
            expectedPeerPlatform: "android"
        )

        XCTAssertTrue(admission.allows(
            localRole: .source,
            peerPlatform: "android",
            peerRole: .sink
        ))
        XCTAssertFalse(admission.allows(
            localRole: .source,
            peerPlatform: "harmonyos",
            peerRole: .sink
        ))
        XCTAssertFalse(admission.allows(
            localRole: .source,
            peerPlatform: nil,
            peerRole: .sink
        ))
        XCTAssertFalse(admission.allows(
            localRole: .source,
            peerPlatform: "android",
            peerRole: .source
        ))
        XCTAssertFalse(admission.allowsSource(peerPlatform: "android", peerRole: nil))
        let spoofed = MacCommercialDirectionAdmission(
            entitlements: signed,
            expectedPeerPlatform: "windows"
        )
        XCTAssertFalse(spoofed.allowsSource(peerPlatform: "android", peerRole: .sink))
        XCTAssertFalse(MacCommercialDirectionAdmission(
            entitlements: signed,
            expectedPeerPlatform: nil
        ).allowsSource(peerPlatform: "android", peerRole: .sink))
    }

    func testSignedV2IncomingDirectionFailsClosedWithoutTrustedReceiverPlatformBinding() {
        let signed = Entitlements(
            commercialGrant: .allDevice,
            castingAuthorized: true,
            mirrorDisplay: true,
            lowLatency: true,
            symmetricRoles: true,
            primaryDisplay: true,
            effectiveDirectionCapabilities: [.androidToMacOS]
        )

        XCTAssertThrowsError(try SessionIntentAuthorizer(entitlements: signed).authorize(
            .init(localRole: .source)
        )) { XCTAssertEqual($0 as? ProjectionAuthorizationError, .commercialAccess) }
        XCTAssertFalse(signed.receiverRoleAuthorized)
        XCTAssertFalse(
            SessionIntentAuthorizer(entitlements: signed).capabilities.localRoles.contains(.sink)
        )
        XCTAssertThrowsError(try SessionIntentAuthorizer(entitlements: signed).authorize(
            .init(localRole: .sink, mode: .mirror)
        )) { XCTAssertEqual($0 as? ProjectionAuthorizationError, .commercialAccess) }
    }

    func testLegacyV1DirectionBehaviorRemainsCompatible() {
        let admission = MacCommercialDirectionAdmission(entitlements: .standard)
        XCTAssertTrue(admission.allows(
            localRole: .source,
            peerPlatform: "android",
            peerRole: .sink
        ))
        XCTAssertTrue(admission.allows(
            localRole: .source,
            peerPlatform: "harmonyos",
            peerRole: .sink
        ))
        XCTAssertTrue(admission.allowsSource(peerPlatform: "android", peerRole: nil))
    }

    func testHostSessionRuntimeKeepsHandshakedFalseWhenSignedPeerRoleIsMissing() throws {
        let signed = Entitlements(
            commercialGrant: .supporter,
            castingAuthorized: true,
            mirrorDisplay: true,
            lowLatency: true,
            symmetricRoles: false,
            primaryDisplay: true,
            effectiveDirectionCapabilities: [.macOSToAndroid]
        )
        let runtime = HostSessionRuntime(
            lifeQ: DispatchQueue(label: "sc.test.direction-admission"),
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try PortableSessionIdentity("mac-direction-v2-test"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            ),
            commercialDirectionAdmission: .init(
                entitlements: signed,
                expectedPeerPlatform: "android"
            )
        )

        XCTAssertFalse(runtime.admitConnectedPeer(peerPlatform: "android", peerRole: nil))
        XCTAssertFalse(runtime.handshaked)
        XCTAssertTrue(runtime.admitConnectedPeer(peerPlatform: "android", peerRole: .sink))
        XCTAssertTrue(runtime.handshaked)
    }

    func testOnlyNativeOwnedEndpointFactsBindV2PeerPlatform() {
        XCTAssertEqual(
            Endpoint.wiredAdb(serial: "android", port: 8888).trustedCommercialPeerPlatform,
            "android"
        )
        XCTAssertEqual(
            Endpoint.wiredHdc(serial: "harmony", port: 8888).trustedCommercialPeerPlatform,
            "harmonyos"
        )
        XCTAssertNil(
            Endpoint.tcp(host: "192.0.2.10", port: 8888).trustedCommercialPeerPlatform
        )
    }
}
