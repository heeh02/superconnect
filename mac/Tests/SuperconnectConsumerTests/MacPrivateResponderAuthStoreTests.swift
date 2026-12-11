import Foundation
import XCTest
import SuperconnectCore
@testable import SuperconnectPrivateReverseSink

final class MacPrivateResponderAuthStoreTests: XCTestCase {
    private final class ManualScheduler: MacPrivateResponderWorkScheduling {
        var work = [() -> Void]()
        func schedule(_ work: @escaping () -> Void) { self.work.append(work) }
        func runFirst() { work.removeFirst()() }
        func runLast() { work.removeLast()() }
    }

    private enum EntropyError: Error { case exhausted }

    private final class FixedEntropy: MacPrivateResponderEntropyProviding {
        let privateScalar: Data
        var values: [Data]

        init(privateScalar: Data, values: [Data]) {
            self.privateScalar = privateScalar
            self.values = values
        }

        func randomBytes(count: Int) throws -> Data {
            guard !values.isEmpty else { throw EntropyError.exhausted }
            return values.removeFirst()
        }

        func ephemeralP256PrivateScalar() throws -> Data { privateScalar }
    }

    private lazy var vectors: [String: Any] = {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("proto/auth-vectors.json")
        return try! JSONSerialization.jsonObject(with: Data(contentsOf: url)) as! [String: Any]
    }()

    func testKnownSecretProofsMatchFrozenVectorAndTamperFails() throws {
        try requireCore()
        let hmac = vectors["hmac"] as! [String: Any]
        let secret = hex(hmac["secretHex"] as! String)
        let macNonce = b64(hmac["macNonceB64"] as! String)
        let tabletNonce = b64(hmac["nonceB64"] as! String)
        let scheduler = ManualScheduler()
        let entropy = FixedEntropy(privateScalar: Data(repeating: 1, count: 32), values: [macNonce])
        let crypto = MacPrivateResponderAuthCryptography(
            entropy: entropy,
            scheduler: scheduler
        )
        let context = operation(10)

        var generated: MacPrivateResponderOperationCompletion<Data>?
        crypto.generateChallenge(context: context) { generated = $0 }
        XCTAssertNil(generated)
        scheduler.runFirst()
        XCTAssertEqual(try generated?.result.get(), macNonce)
        XCTAssertEqual(generated?.context, context)

        let request = MacPrivateResponderPeerProofRequest(
            context: context,
            localIdentity: hmac["macPeerId"] as! String,
            peerIdentity: hmac["tabletPeerId"] as! String,
            credential: secret,
            challenge: macNonce,
            proof: b64(hmac["proofPadB64"] as! String)
        )
        var verified: MacPrivateResponderOperationCompletion<Bool>?
        crypto.verifyPeerProof(request) { verified = $0 }
        scheduler.runFirst()
        XCTAssertEqual(try verified?.result.get(), true)

        var tampered = request.proof
        tampered[0] ^= 0x80
        var rejected: MacPrivateResponderOperationCompletion<Bool>?
        crypto.verifyPeerProof(.init(
            context: context,
            localIdentity: request.localIdentity,
            peerIdentity: request.peerIdentity,
            credential: secret,
            challenge: macNonce,
            proof: tampered
        )) { rejected = $0 }
        scheduler.runFirst()
        XCTAssertEqual(try rejected?.result.get(), false)

        var mutual: MacPrivateResponderOperationCompletion<Data>?
        crypto.createMutualProof(.init(
            context: context,
            localIdentity: request.localIdentity,
            peerIdentity: request.peerIdentity,
            credential: secret,
            peerChallenge: tabletNonce
        )) { mutual = $0 }
        scheduler.runFirst()
        XCTAssertEqual(try mutual?.result.get(), b64(hmac["proofMacB64"] as! String))
    }

    func testEnrollmentMatchesFrozenEcdhHkdfAndSealVector() throws {
        try requireCore()
        let hmac = vectors["hmac"] as! [String: Any]
        let ecdh = vectors["ecdh"] as! [String: Any]
        let secret = hex(ecdh["plaintextSecretHex"] as! String)
        let challenge = b64(hmac["macNonceB64"] as! String)
        let salt = b64(ecdh["saltB64"] as! String)
        let nonce = b64(ecdh["aeadNonceB64"] as! String)
        let scheduler = ManualScheduler()
        let entropy = FixedEntropy(
            privateScalar: hex(ecdh["macEphScalarHex"] as! String),
            values: [secret, challenge, salt, nonce]
        )
        let crypto = MacPrivateResponderAuthCryptography(
            entropy: entropy,
            scheduler: scheduler
        )
        var completion: MacPrivateResponderOperationCompletion<MacPrivateResponderEnrollmentMaterial>?
        crypto.prepareEnrollment(.init(
            context: operation(20),
            localIdentity: hmac["macPeerId"] as! String,
            peerIdentity: hmac["tabletPeerId"] as! String,
            peerEnrollmentPublicKey: b64(ecdh["tabletEphPubB64"] as! String)
        )) { completion = $0 }
        XCTAssertNil(completion)
        scheduler.runFirst()

        let material = try XCTUnwrap(completion).result.get()
        XCTAssertEqual(material.candidateCredential, secret)
        XCTAssertEqual(material.challenge, challenge)
        XCTAssertEqual(material.localEnrollmentPublicKey, b64(ecdh["macEphPubB64"] as! String))
        XCTAssertEqual(material.envelope.encryptedSecret, b64(ecdh["encSecretB64"] as! String))
        XCTAssertEqual(material.envelope.salt, salt)
        XCTAssertEqual(material.envelope.nonce, nonce)
    }

    func testCredentialStoreKeepsTypedOldCompletionsAndCancelsPendingWrite() throws {
        let scheduler = ManualScheduler()
        let backing = InMemoryPairSecretStore()
        let original = Data(repeating: 0x2A, count: 32)
        XCTAssertEqual(backing.storeIfAbsent(original, for: "pad"), .inserted)
        let store = MacPrivateResponderPairSecretCredentialStore(
            store: backing,
            scheduler: scheduler
        )
        let old = operation(30)
        let current = operation(31)
        var completionOrder = [MacPrivateResponderOperationContext]()
        store.load(context: old, peer: "pad") { completion in
            completionOrder.append(completion.context)
            XCTAssertEqual(try? completion.result.get(), .present(original))
        }
        store.load(context: current, peer: "pad") { completion in
            completionOrder.append(completion.context)
            XCTAssertEqual(try? completion.result.get(), .present(original))
        }
        scheduler.runLast()
        scheduler.runFirst()
        XCTAssertEqual(completionOrder, [current, old])

        var cancelledCompletion = false
        let replacement = Data(repeating: 0x3B, count: 32)
        store.write(context: operation(32), peer: "pad", credential: replacement) { _ in
            cancelledCompletion = true
        }
        store.cancelWrite(context: operation(32))
        scheduler.runFirst()
        XCTAssertFalse(cancelledCompletion)
        XCTAssertEqual(backing.secret(for: "pad"), original)

        var writeResult: Result<Void, MacPrivateResponderPlatformError>?
        store.write(context: operation(33), peer: "pad", credential: replacement) {
            writeResult = $0.result
        }
        scheduler.runFirst()
        XCTAssertThrowsError(try writeResult?.get())
        XCTAssertEqual(backing.secret(for: "pad"), original,
                       "known credentials require explicit removal before re-enrollment")
    }

    func testInvalidEntropyAndMalformedStoredSecretFailClosed() throws {
        try requireCore()
        let scheduler = ManualScheduler()
        let crypto = MacPrivateResponderAuthCryptography(
            entropy: FixedEntropy(privateScalar: Data(count: 31), values: [Data(count: 31)]),
            scheduler: scheduler
        )
        var challenge: MacPrivateResponderOperationCompletion<Data>?
        crypto.generateChallenge(context: operation(40)) { challenge = $0 }
        scheduler.runFirst()
        XCTAssertThrowsError(try XCTUnwrap(challenge).result.get())

        let backing = InMemoryPairSecretStore()
        XCTAssertEqual(backing.storeIfAbsent(Data(count: 31), for: "pad"), .inserted)
        let store = MacPrivateResponderPairSecretCredentialStore(store: backing, scheduler: scheduler)
        var read: MacPrivateResponderCredentialRead?
        store.load(context: operation(41), peer: "pad") { read = try? $0.result.get() }
        scheduler.runFirst()
        XCTAssertEqual(read, .unavailable)
    }

    private func operation(_ rawValue: UInt64) -> MacPrivateResponderOperationContext {
        MacPrivateResponderOperationContext(
            generation: PortableSessionGeneration(rawValue: 9)!,
            operation: PortableSessionOperationID(rawValue: rawValue)!
        )
    }

    private func hex(_ string: String) -> Data {
        stride(from: 0, to: string.count, by: 2).reduce(into: Data()) { data, offset in
            let start = string.index(string.startIndex, offsetBy: offset)
            let end = string.index(start, offsetBy: 2)
            data.append(UInt8(string[start..<end], radix: 16)!)
        }
    }

    private func b64(_ string: String) -> Data { Data(base64Encoded: string)! }

    private func requireCore() throws {
        guard PortableSessionRuntime.usesPortableCore else {
            throw XCTSkip("active Rust session ABI is disabled")
        }
    }
}
