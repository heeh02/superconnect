import Foundation
import SuperconnectCore
import SuperconnectMacPlatform
import XCTest
@testable import superconnect_app_standard

final class MacOpticalEvidenceRoutingTests: XCTestCase {
    func testRouterSecondProducerClaimTerminatesWithoutNilFallback() throws {
        let lease = try authorizedLease()
        var terminals: [String] = []
        let router = makeRouter(terminals: { terminals.append($0) })
        let context = makeContext(lease: lease)

        let first = router.claimOpticalConfiguration(for: context)
        XCTAssertTrue(first.accepted)
        XCTAssertNotNil(first.configuration)
        let second = router.claimOpticalConfiguration(for: context)

        XCTAssertFalse(second.accepted)
        XCTAssertNil(second.configuration)
        XCTAssertEqual(terminals, ["producer-claim"])
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    func testRouterUDPDowngradeTerminatesEvidenceBeforeRebuild() throws {
        let lease = try authorizedLease()
        var terminals: [String] = []
        let router = makeRouter(terminals: { terminals.append($0) })
        router.currentContext = makeContext(lease: lease)

        XCTAssertTrue(router.rejectOpticalDowngradeIfNeeded())
        XCTAssertEqual(terminals, ["udp-downgrade"])
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    func testSourceReconfigureTerminatesBeforeDisplayOrProducerMutation() throws {
        let lease = try authorizedLease()
        let lifeQ = DispatchQueue(label: "optical-source-reconfigure")
        let lock = NSLock()
        let graph = DisplayGraphMutationCoordinator()
        let pipeline = HostSourcePipeline(
            lifeQ: lifeQ,
            frameLock: lock,
            sourceConfiguration: MacSourceConfigurationResolver(maxFps: 120),
            telemetry: HostTelemetryRuntime(frameLock: lock),
            primaryDisplayDriver: OptionalPrimaryDisplayDriver(),
            displayGraphParticipant: graph.makeParticipant { work in lifeQ.async(execute: work) },
            resourceDrainBarrier: HostResourceDrainBarrier()
        )
        var terminals: [String] = []
        pipeline.configure(hooks: HostSourcePipeline.Hooks(
            isCurrentGeneration: { $0 == 2 },
            retry: { _ in XCTFail("evidence reconfigure must not retry") },
            connected: {},
            state: { _ in },
            primaryDisplay: { _ in },
            diag: { _ in },
            opticalEvidenceTerminal: { terminals.append($0) }
        ))
        let context = HostSourcePipelineContext(
            media: makeContext(lease: lease),
            projectionIntent: ProjectionIntent()
        )

        pipeline.reconfigure(context, caps: nil)

        XCTAssertEqual(terminals, ["reconfigure"])
        XCTAssertEqual(lease.snapshot(), .terminated)
    }

    func testOrdinaryRouterClaimAndDowngradeGuardRemainNoOps() {
        var terminals: [String] = []
        let router = makeRouter(terminals: { terminals.append($0) })
        let context = makeContext(lease: nil)
        let claim = router.claimOpticalConfiguration(for: context)

        XCTAssertTrue(claim.accepted)
        XCTAssertNil(claim.configuration)
        router.currentContext = context
        XCTAssertFalse(router.rejectOpticalDowngradeIfNeeded())
        XCTAssertTrue(terminals.isEmpty)
    }

    private func makeRouter(terminals: @escaping (String) -> Void) -> HostMediaRouter {
        let lock = NSLock()
        let router = HostMediaRouter(
            lifeQ: DispatchQueue(label: "optical-router"),
            frameLock: lock,
            sourceConfiguration: MacSourceConfigurationResolver(maxFps: 120),
            telemetry: HostTelemetryRuntime(frameLock: lock)
        )
        router.configure(hooks: HostMediaRouter.Hooks(
            isCurrentGeneration: { $0 == 2 },
            retry: { _ in XCTFail("evidence routing must not retry") },
            connected: {},
            diag: { _ in },
            opticalEvidenceTerminal: terminals
        ))
        return router
    }

    private func makeContext(
        lease: MacOpticalEvidenceSessionLease?
    ) -> HostMediaSessionContext {
        let transport = TcpTransport(host: "127.0.0.1", port: 8_888)
        let session = Session(
            transport: transport,
            role: "mac",
            localIdentity: try! PortableSessionIdentity("optical-routing-host")
        )
        return HostMediaSessionContext(
            generation: 2,
            host: "127.0.0.1",
            avoidVirtualInterfaces: false,
            lowLatencyEnabled: false,
            bitrateMbps: 50,
            session: session,
            transport: transport,
            opticalEvidenceSessionLease: lease
        )
    }

    private func authorizedLease() throws -> MacOpticalEvidenceSessionLease {
        let now = UInt64(Date().timeIntervalSince1970.rounded(.down))
        let peer = "harmony-peer-routing"
        let contract = MacOpticalEvidenceLaunchContract(
            sourceSHA: String(repeating: "1", count: 40),
            bundleIdentifier: "com.superconnect.standard",
            executableSHA256: String(repeating: "2", count: 64),
            sessionIDHashHex: String(repeating: "3", count: 64),
            receiverGeneration: 7,
            expectedPeerIdentityHashHex: MacOpticalEvidenceDomainHash.peerIdentity(peer),
            expectedHostConnectionGeneration: 2,
            expiresAtUnixSeconds: now + 60
        )
        let lease = MacOpticalEvidenceSessionLease(grant: try MacOpticalEvidenceLaunchGrant(
            contract: contract,
            bindingHashHex: String(repeating: "5", count: 64),
            claimedAtUnixSeconds: now
        ))
        try lease.registerSessionOpen(hostConnectionGeneration: 2)
        try lease.authorizeAuthenticatedPeer(
            peerIdentity: peer,
            hostConnectionGeneration: 2,
            hasAuthenticatedRecords: true
        )
        return lease
    }
}
