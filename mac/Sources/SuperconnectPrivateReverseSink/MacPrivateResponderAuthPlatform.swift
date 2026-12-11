import Foundation
import SuperconnectCore

/// Platform-owned scheduling boundary. Production may inject a serial Dispatch queue; tests inject a
/// deterministic executor. The auth adapter itself never chooses a queue or performs platform I/O.
public protocol MacPrivateResponderWorkScheduling: AnyObject {
    func schedule(_ work: @escaping () -> Void)
}

/// Security-sensitive values are supplied by the platform so deterministic auth remains in Core and
/// neither the private driver nor Core owns a global entropy source.
public protocol MacPrivateResponderEntropyProviding: AnyObject {
    func randomBytes(count: Int) throws -> Data
    func ephemeralP256PrivateScalar() throws -> Data
}

/// Experimental responder cryptography. All seven deterministic SC-AUTH-v1 operations route through the
/// public Core adapter, which is Rust-backed in product compositions; no FFI layout is duplicated here.
public final class MacPrivateResponderAuthCryptography: MacPrivateResponderCryptography {
    private let cryptography: any SessionAuthCryptography
    private let entropy: any MacPrivateResponderEntropyProviding
    private let scheduler: any MacPrivateResponderWorkScheduling

    public init(
        cryptography: any SessionAuthCryptography = SessionAuthCryptographyProvider.active,
        entropy: any MacPrivateResponderEntropyProviding,
        scheduler: any MacPrivateResponderWorkScheduling
    ) {
        self.cryptography = cryptography
        self.entropy = entropy
        self.scheduler = scheduler
    }

    public func prepareEnrollment(
        _ request: MacPrivateResponderEnrollmentRequest,
        completion: @escaping (
            MacPrivateResponderOperationCompletion<MacPrivateResponderEnrollmentMaterial>
        ) -> Void
    ) {
        scheduler.schedule { [cryptography, entropy] in
            let result: Result<MacPrivateResponderEnrollmentMaterial, MacPrivateResponderPlatformError>
            do {
                try cryptography.validatePeerID(request.localIdentity)
                try cryptography.validatePeerID(request.peerIdentity)
                let privateScalar = try entropy.ephemeralP256PrivateScalar()
                let credential = try entropy.randomBytes(count: 32)
                let challenge = try entropy.randomBytes(count: 32)
                let salt = try entropy.randomBytes(count: 16)
                let nonce = try entropy.randomBytes(count: 12)
                try Self.require(privateScalar, count: 32)
                try Self.require(credential, count: 32)
                try Self.require(challenge, count: 32)
                try Self.require(salt, count: 16)
                try Self.require(nonce, count: 12)
                let publicKey = try cryptography.publicKey(privateScalar: privateScalar)
                let pairKey = try cryptography.derivePairKey(
                    privateScalar: privateScalar,
                    peerPublicKey: request.peerEnrollmentPublicKey,
                    salt: salt
                )
                let sealed = try cryptography.sealPairSecret(
                    credential,
                    pairKey: pairKey,
                    nonce: nonce
                )
                guard sealed.count == 48 else {
                    throw SessionAuthCryptoError.invalidArgument
                }
                let envelope = MacPrivateResponderPairSecretEnvelope(
                    encryptedSecret: sealed,
                    salt: salt,
                    nonce: nonce
                )
                result = .success(MacPrivateResponderEnrollmentMaterial(
                    candidateCredential: credential,
                    challenge: challenge,
                    envelope: envelope,
                    localEnrollmentPublicKey: publicKey
                ))
            } catch {
                result = .failure(Self.platformError(error, operation: "enrollment"))
            }
            completion(.init(context: request.context, result: result))
        }
    }

    public func generateChallenge(
        context: MacPrivateResponderOperationContext,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    ) {
        scheduler.schedule { [entropy] in
            let result: Result<Data, MacPrivateResponderPlatformError>
            do {
                let challenge = try entropy.randomBytes(count: 32)
                try Self.require(challenge, count: 32)
                result = .success(challenge)
            } catch {
                result = .failure(Self.platformError(error, operation: "challenge"))
            }
            completion(.init(context: context, result: result))
        }
    }

    public func verifyPeerProof(
        _ request: MacPrivateResponderPeerProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Bool>) -> Void
    ) {
        scheduler.schedule { [cryptography] in
            let direction = SessionAuthProofDirection.tabletToMac(
                macPeerID: request.localIdentity,
                tabletPeerID: request.peerIdentity,
                macNonce: request.challenge
            )
            let result: Result<Bool, MacPrivateResponderPlatformError>
            do {
                try cryptography.verifyProof(
                    request.proof,
                    secret: request.credential,
                    direction: direction
                )
                result = .success(true)
            } catch SessionAuthCryptoError.authenticationFailed {
                result = .success(false)
            } catch {
                result = .failure(Self.platformError(error, operation: "verify_proof"))
            }
            completion(.init(context: request.context, result: result))
        }
    }

    public func createMutualProof(
        _ request: MacPrivateResponderMutualProofRequest,
        completion: @escaping (MacPrivateResponderOperationCompletion<Data>) -> Void
    ) {
        scheduler.schedule { [cryptography] in
            let result: Result<Data, MacPrivateResponderPlatformError>
            do {
                let proof = try cryptography.createProof(
                    secret: request.credential,
                    direction: .macToTablet(
                        macPeerID: request.localIdentity,
                        tabletPeerID: request.peerIdentity,
                        tabletNonce: request.peerChallenge
                    )
                )
                result = .success(proof)
            } catch {
                result = .failure(Self.platformError(error, operation: "create_proof"))
            }
            completion(.init(context: request.context, result: result))
        }
    }

    private static func require(_ data: Data, count: Int) throws {
        guard data.count == count else { throw SessionAuthCryptoError.invalidArgument }
    }

    private static func platformError(_ error: Error, operation: String)
        -> MacPrivateResponderPlatformError
    {
        let suffix: String
        switch error {
        case SessionAuthCryptoError.invalidPeerID: suffix = "invalid_identity"
        case SessionAuthCryptoError.authenticationFailed: suffix = "authentication_failed"
        case is SessionAuthCryptoError: suffix = "invalid_material"
        default: suffix = "platform_failure"
        }
        return MacPrivateResponderPlatformError("auth_\(operation)_\(suffix)")
    }
}
