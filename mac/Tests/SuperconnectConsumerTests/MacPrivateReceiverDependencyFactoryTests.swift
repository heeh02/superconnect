import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateReceiverDependencyFactoryTests: XCTestCase {
    func testEveryOwnerReceivesIndependentStatefulDrivers() throws {
        let dependencies = try makeDependencies()
        let first = wireContext(owner: 1, wire: 11, session: 21)
        let second = wireContext(owner: 2, wire: 12, session: 22)

        let firstTimer = try dependencies.makeTimer(first)
        let secondTimer = try dependencies.makeTimer(second)
        let firstStore = try dependencies.makeCredentialStore(first)
        let secondStore = try dependencies.makeCredentialStore(second)
        let firstApproval = try dependencies.makeApproval(first)
        let secondApproval = try dependencies.makeApproval(second)
        let firstCrypto = try dependencies.makeCryptography(first)
        let secondCrypto = try dependencies.makeCryptography(second)
        let firstCapability = try dependencies.makeCapability(first)
        let secondCapability = try dependencies.makeCapability(second)

        XCTAssertFalse(firstTimer === secondTimer)
        XCTAssertFalse(firstStore === secondStore)
        XCTAssertFalse(firstApproval === secondApproval)
        XCTAssertFalse(firstCrypto === secondCrypto)
        XCTAssertFalse(firstCapability === secondCapability)
        XCTAssertTrue(firstTimer is MacPrivateResponderHandshakeTimerDriver)
        XCTAssertTrue(firstStore is MacPrivateResponderPairSecretCredentialStore)
        XCTAssertTrue(firstApproval is MacPrivateResponderEnrollmentApprovalDriver)
        XCTAssertTrue(firstCrypto is MacPrivateResponderAuthCryptography)
        XCTAssertTrue(firstCapability is MacPrivateResponderCapabilityDriver)
    }

    func testApprovalPassesExactOwnerContextAndRejectsStaleSessionGeneration() throws {
        let harness = ApprovalHarness()
        let dependencies = try makeDependencies(approval: harness.approve)
        let ownerContext = wireContext(owner: 7, wire: 31, session: 41)
        let approval = try XCTUnwrap(
            try dependencies.makeApproval(ownerContext)
                as? MacPrivateResponderEnrollmentApprovalDriver
        )
        let current = operation(session: 41, operation: 51)
        let stale = operation(session: 42, operation: 52)
        var currentCompletion: MacPrivateResponderOperationCompletion<Bool>?
        var staleCompletion: MacPrivateResponderOperationCompletion<Bool>?

        approval.requestApproval(
            context: current,
            peer: "tablet-host",
            peerEnrollmentPublicKey: Data([4, 1, 2, 3])
        ) { currentCompletion = $0 }
        approval.requestApproval(
            context: stale,
            peer: "tablet-host",
            peerEnrollmentPublicKey: Data([4, 5, 6, 7])
        ) { staleCompletion = $0 }
        approval.waitUntilIdleForTesting()

        XCTAssertEqual(harness.requests.count, 1)
        XCTAssertEqual(harness.requests[0].ownerContext, ownerContext)
        XCTAssertEqual(harness.requests[0].operationContext, current)
        XCTAssertEqual(staleCompletion?.context, stale)
        XCTAssertThrowsError(try XCTUnwrap(staleCompletion).result.get())

        harness.completions[0](.success(true))
        approval.waitUntilIdleForTesting()
        XCTAssertEqual(currentCompletion?.context, current)
        XCTAssertEqual(try XCTUnwrap(currentCompletion).result.get(), true)
    }

    func testInjectedCredentialStoreIsTheOnlyPersistenceBoundary() throws {
        let backing = RecordingPairSecretStore()
        let dependencies = try makeDependencies(store: backing)
        let context = wireContext(owner: 8, wire: 61, session: 71)
        let store = try dependencies.makeCredentialStore(context)
        let secret = Data(repeating: 0x5A, count: 32)
        let writeFinished = expectation(description: "credential write")
        let readFinished = expectation(description: "credential read")

        store.write(
            context: operation(session: 71, operation: 81),
            peer: "tablet-host",
            credential: secret
        ) { completion in
            if case .failure(let error) = completion.result {
                XCTFail("credential write failed: \(error)")
            }
            writeFinished.fulfill()
        }
        wait(for: [writeFinished], timeout: 2)
        XCTAssertEqual(backing.storedPeerIDs, ["tablet-host"])
        XCTAssertEqual(backing.secret(for: "tablet-host"), secret)

        store.load(
            context: operation(session: 71, operation: 82),
            peer: "tablet-host"
        ) { completion in
            XCTAssertEqual(try? completion.result.get(), .present(secret))
            readFinished.fulfill()
        }
        wait(for: [readFinished], timeout: 2)
    }

    func testFactoryCryptographyUsesRealEntropyAndActiveCoreP256() throws {
        guard SessionAuthCryptographyProvider.active.backend == .rustCore else {
            throw XCTSkip("active Rust auth backend is disabled")
        }
        let dependencies = try makeDependencies()
        let context = wireContext(owner: 9, wire: 91, session: 101)
        let cryptography = try dependencies.makeCryptography(context)
        let peerScalar = AuthCrypto.newEphemeralPrivateScalar()
        let peerPublicKey = try SessionAuthCryptographyProvider.active.publicKey(
            privateScalar: peerScalar
        )
        let finished = expectation(description: "real enrollment material")

        cryptography.prepareEnrollment(.init(
            context: operation(session: 101, operation: 111),
            localIdentity: "mac-receiver",
            peerIdentity: "tablet-host",
            peerEnrollmentPublicKey: peerPublicKey
        )) { completion in
            do {
                let material = try completion.result.get()
                XCTAssertEqual(material.candidateCredential.count, 32)
                XCTAssertEqual(material.challenge.count, 32)
                XCTAssertEqual(material.localEnrollmentPublicKey.count, 65)
                XCTAssertEqual(material.envelope.encryptedSecret.count, 48)
                XCTAssertEqual(material.envelope.salt.count, 16)
                XCTAssertEqual(material.envelope.nonce.count, 12)
            } catch {
                XCTFail("real Core enrollment failed: \(error)")
            }
            finished.fulfill()
        }
        wait(for: [finished], timeout: 3)
    }

    func testInvalidCapabilityAuthorizationFailsBeforeAnyOwnerIsConstructed() {
        let invalid = MacPrivateReceiverDependencyConfiguration(
            capability: .init(
                localRole: .receiver,
                desiredPeerRole: .host,
                projection: .mirror,
                authorizedCapabilities: [.mediaReceiver, .transportTCP]
            )
        )

        XCTAssertThrowsError(try MacPrivateReceiverDependencyFactory.make(
            configuration: invalid,
            pairSecretStore: InMemoryPairSecretStore(),
            approval: { _, _ in XCTFail("invalid configuration must not present approval") }
        )) {
            XCTAssertEqual(
                $0 as? MacPrivateReceiverDependencyFactoryError,
                .invalidCapability
            )
        }
    }

    private func makeDependencies(
        store: (any PairSecretStore)? = nil,
        approval: @escaping MacPrivateResponderEnrollmentApprovalDriver.Approval = {
            _, completion in completion(.success(false))
        }
    ) throws -> MacPrivateReceiverConnectionDependencies {
        try MacPrivateReceiverDependencyFactory.make(
            configuration: .init(capability: .init(
                localRole: .receiver,
                desiredPeerRole: .host,
                projection: .extend,
                authorizedCapabilities: [
                    .mediaReceiver,
                    .projectionExtend,
                    .transportTCP,
                ]
            )),
            pairSecretStore: store ?? InMemoryPairSecretStore(),
            approval: approval
        )
    }

    private func wireContext(
        owner: UInt64,
        wire: UInt64,
        session: UInt64
    ) -> MacPrivateSessionControlWireContext {
        .init(
            owner: MacReceiverTransportOwnerID(rawValue: owner)!,
            wireGeneration: MacReceiverWireGeneration(rawValue: wire)!,
            sessionGeneration: PortableSessionGeneration(rawValue: session)!
        )
    }

    private func operation(
        session: UInt64,
        operation: UInt64
    ) -> MacPrivateResponderOperationContext {
        .init(
            generation: PortableSessionGeneration(rawValue: session)!,
            operation: PortableSessionOperationID(rawValue: operation)!
        )
    }
}

private final class ApprovalHarness {
    var requests = [MacPrivateResponderEnrollmentApprovalRequest]()
    var completions = [(Result<Bool, MacPrivateResponderPlatformError>) -> Void]()

    func approve(
        _ request: MacPrivateResponderEnrollmentApprovalRequest,
        completion: @escaping (Result<Bool, MacPrivateResponderPlatformError>) -> Void
    ) {
        requests.append(request)
        completions.append(completion)
    }
}

private final class RecordingPairSecretStore: PairSecretStore {
    private let lock = NSLock()
    private var secrets = [String: Data]()
    private var stored = [String]()

    var storedPeerIDs: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func secret(for peerId: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return secrets[peerId]
    }

    func storeIfAbsent(_ secret: Data, for peerId: String) -> PairSecretStoreWriteResult {
        lock.lock()
        defer { lock.unlock() }
        if let known = secrets[peerId] { return known == secret ? .unchanged : .conflict }
        secrets[peerId] = secret
        stored.append(peerId)
        return .inserted
    }

    func remove(for peerId: String) {
        lock.lock()
        secrets[peerId] = nil
        lock.unlock()
    }
}
