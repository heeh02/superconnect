import Combine
import Foundation
import SuperconnectCore
import SuperconnectMacPlatform
import XCTest
@testable import superconnect_app_standard

final class MacOpticalEvidenceHostIntegrationTests: XCTestCase {
    private final class OpenRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [(String, UInt16)] = []
        func append(_ host: String, _ port: UInt16) { locked { values.append((host, port)) } }
        var count: Int { locked { values.count } }
        private func locked<T>(_ body: () -> T) -> T {
            lock.lock(); defer { lock.unlock() }; return body()
        }
    }

    func testProductRecoveryPathClaimsExpectedGenerationTwoAndRetryIsTerminal() async throws {
        let lease = try makeLease(expectedHostGeneration: 2)
        let opens = OpenRecorder()
        let host = HostConnection(
            pairingRuntime: pairingRuntime("optical-recovery-host"),
            sessionOpenProbe: { address, port, _ in opens.append(address, port) },
            opticalEvidenceSessionLease: lease
        )
        let states = StateRecorder()
        let subscription = host.statePublisher.sink { states.append($0) }
        let source = ConnectionRecoverySource(
            isWireless: false,
            refreshEndpoint: { .wiredHdc(serial: "qa-pad", port: 8_888) },
            openEndpoint: { _ in .ready(.dial(host: "127.0.0.1", port: 8_888)) }
        )

        XCTAssertTrue(host.startRecovering(with: source))
        await eventually { opens.count == 1 }
        XCTAssertEqual(host.lifeQ.sync { host.generation }, 2)
        XCTAssertEqual(lease.snapshot(), .sessionOpening(hostConnectionGeneration: 2))

        host.lifeQ.async { host.retry(generation: 2) }
        await eventually { lease.snapshot() == .terminated }
        await eventually { states.last == .failed(.connectionFailed) }
        XCTAssertEqual(opens.count, 1, "retry must not open an unwatermarked second Session")
        subscription.cancel()
    }

    func testLegacyDirectGenerationOneCannotConsumeGenerationTwoContract() async throws {
        let lease = try makeLease(expectedHostGeneration: 2)
        let opens = OpenRecorder()
        let host = HostConnection(
            pairingRuntime: pairingRuntime("optical-legacy-host"),
            sessionOpenProbe: { address, port, _ in opens.append(address, port) },
            opticalEvidenceSessionLease: lease
        )
        let states = StateRecorder()
        let subscription = host.statePublisher.sink { states.append($0) }

        host.start(over: .dial(host: "127.0.0.1", port: 8_888))
        await eventually { lease.snapshot() == .terminated }
        await eventually { states.last == .failed(.connectionFailed) }
        XCTAssertEqual(opens.count, 0)
        XCTAssertFalse(host.lifeQ.sync { host.running })
        subscription.cancel()
    }

    func testOrdinaryHostRetainsExistingRetryBehavior() async {
        let opens = OpenRecorder()
        let host = HostConnection(
            pairingRuntime: pairingRuntime("ordinary-retry-host"),
            retryClock: ImmediateClock(),
            sessionOpenProbe: { address, port, _ in opens.append(address, port) }
        )
        host.start(over: .dial(host: "127.0.0.1", port: 8_888))
        await eventually { opens.count == 1 }
        host.lifeQ.async { host.retry(generation: 1) }
        await eventually { opens.count == 2 }
        XCTAssertTrue(host.lifeQ.sync { host.running })
        host.disconnect()
    }

    private final class StateRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [ConnectionState] = []
        func append(_ value: ConnectionState) { locked { values.append(value) } }
        var last: ConnectionState? { locked { values.last } }
        private func locked<T>(_ body: () -> T) -> T {
            lock.lock(); defer { lock.unlock() }; return body()
        }
    }

    private actor ImmediateClock: RetryClock {
        func sleep(for seconds: TimeInterval) async { _ = seconds }
    }

    private func pairingRuntime(_ identity: String) -> MacPairingRuntimeContext {
        MacPairingRuntimeContext(
            localIdentity: try! PortableSessionIdentity(identity),
            pairSecretStore: InMemoryPairSecretStore(),
            persistenceMode: .productIsolated(.sharedKeychainEntitlementUnavailable)
        )
    }

    private func makeLease(expectedHostGeneration: Int) throws -> MacOpticalEvidenceSessionLease {
        let now = UInt64(Date().timeIntervalSince1970.rounded(.down))
        let contract = MacOpticalEvidenceLaunchContract(
            sourceSHA: String(repeating: "1", count: 40),
            bundleIdentifier: "com.superconnect.standard",
            executableSHA256: String(repeating: "2", count: 64),
            sessionIDHashHex: String(repeating: "3", count: 64),
            receiverGeneration: 7,
            expectedPeerIdentityHashHex: MacOpticalEvidenceDomainHash.peerIdentity("harmony-peer-qa"),
            expectedHostConnectionGeneration: expectedHostGeneration,
            expiresAtUnixSeconds: now + 60
        )
        return MacOpticalEvidenceSessionLease(grant: try MacOpticalEvidenceLaunchGrant(
            contract: contract,
            bindingHashHex: String(repeating: "5", count: 64),
            claimedAtUnixSeconds: now
        ))
    }

    private func eventually(
        timeout: TimeInterval = 2,
        condition: @escaping () -> Bool
    ) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        XCTAssertTrue(condition())
    }
}
