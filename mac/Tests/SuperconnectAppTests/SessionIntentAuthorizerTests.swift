import XCTest
import SuperconnectCore
import SuperconnectMacPlatform
@testable import superconnect_app_standard

final class SessionIntentAuthorizerTests: XCTestCase {
    func testDirectCastingFeatures() throws {
        for mode in [ProjectionMode.extend, .mirror, .primary] {
            for input in [InputPolicy.viewOnly, .remoteControl] {
                for transport in [TransportProfile.tcp, .udpV2] {
                    let intent = ProjectionIntent(
                        mode: mode, inputPolicy: input, transportProfile: transport
                    )
                    XCTAssertEqual(try SessionIntentAuthorizer.authorize(intent), intent)
                }
            }
        }
        let receiver = ProjectionIntent(localRole: .sink, mode: .mirror, inputPolicy: .viewOnly)
        XCTAssertEqual(try SessionIntentAuthorizer.authorize(receiver), receiver)
    }

    func testUnimplementedInputAndTransportAreRejected() {
        XCTAssertThrowsError(try SessionIntentAuthorizer.authorize(.init(inputPolicy: .requestControl))) {
            XCTAssertEqual($0 as? ProjectionAuthorizationError, .inputPolicy(.requestControl))
        }
        XCTAssertThrowsError(try SessionIntentAuthorizer.authorize(.init(transportProfile: .quic))) {
            XCTAssertEqual($0 as? ProjectionAuthorizationError, .transportProfile(.quic))
        }
    }

    func testHostRequiresTheCommittedSinkRole() throws {
        let runtime = HostSessionRuntime(
            lifeQ: DispatchQueue(label: "sc.test.role-admission"),
            pairingRuntime: MacPairingRuntimeContext(
                localIdentity: try PortableSessionIdentity("mac-source-test"),
                pairSecretStore: InMemoryPairSecretStore(),
                persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
            )
        )
        XCTAssertFalse(runtime.admitConnectedPeer(peerRole: .source))
        XCTAssertFalse(runtime.handshaked)
        XCTAssertTrue(runtime.admitConnectedPeer(peerRole: .sink))
        XCTAssertTrue(runtime.handshaked)
        _ = runtime.teardown()
        XCTAssertFalse(runtime.handshaked)
        XCTAssertFalse(runtime.admitConnectedPeer(peerRole: nil))
        XCTAssertFalse(runtime.handshaked)
    }
}
