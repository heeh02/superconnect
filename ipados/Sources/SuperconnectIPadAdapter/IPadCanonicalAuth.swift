import Foundation
import Security

public enum IPadAuthError: Error, Equatable {
    case invalidValue
    case randomFailure(OSStatus)
    case coreFailure(Int32)
}

public enum IPadAuthWireMessage: Equatable {
    case auth(proof: Data, challenge: Data)
    case authAck(proof: Data)
    case pairSecret(sealed: Data, salt: Data, nonce: Data)
}

/// Typed adapter for the canonical SC-AUTH-v1 implementation in Rust.
public enum IPadCanonicalAuth {
    public static func randomBytes(count: Int) throws -> Data {
        guard count > 0, count <= 128 else { throw IPadAuthError.invalidValue }
        var output = Data(count: count)
        let status = output.withUnsafeMutableBytes { bytes in
            SecRandomCopyBytes(kSecRandomDefault, bytes.count, bytes.baseAddress!)
        }
        guard status == errSecSuccess else { throw IPadAuthError.randomFailure(status) }
        return output
    }

    public static func publicKey(privateScalar: Data) throws -> Data {
        guard privateScalar.count == Int(SC_AUTH_P256_PRIVATE_BYTES) else {
            throw IPadAuthError.invalidValue
        }
        var request = ScAuthP256PrivateRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthP256PrivateRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        copy(privateScalar, into: &request.private_scalar)
        defer { zero(&request) }
        var output = ScAuthP256PublicKeyV1()
        output.struct_size = UInt32(MemoryLayout<ScAuthP256PublicKeyV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_auth_p256_public_from_private_v1(&request, &output)
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        return data(output.public_key)
    }

    public static func derivePairKey(
        privateScalar: Data, peerPublicKey: Data, salt: Data
    ) throws -> Data {
        guard privateScalar.count == Int(SC_AUTH_P256_PRIVATE_BYTES),
              peerPublicKey.count == Int(SC_AUTH_P256_PUBLIC_BYTES),
              salt.count == Int(SC_AUTH_PAIRING_SALT_BYTES) else {
            throw IPadAuthError.invalidValue
        }
        var request = ScAuthPairKeyDeriveRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthPairKeyDeriveRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        copy(privateScalar, into: &request.private_scalar)
        copy(peerPublicKey, into: &request.peer_public_key)
        copy(salt, into: &request.pairing_salt)
        defer { zero(&request) }
        var output = ScAuthPairKeyV1()
        output.struct_size = UInt32(MemoryLayout<ScAuthPairKeyV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_auth_pair_key_derive_v1(&request, &output)
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        defer { zero(&output) }
        return data(output.pair_key)
    }

    public static func sealPairSecret(
        secret: Data, pairKey: Data, nonce: Data
    ) throws -> Data {
        guard secret.count == Int(SC_AUTH_PAIR_SECRET_BYTES),
              pairKey.count == Int(SC_AUTH_PAIR_KEY_BYTES),
              nonce.count == Int(SC_AUTH_AEAD_NONCE_BYTES) else {
            throw IPadAuthError.invalidValue
        }
        var request = ScAuthSealRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthSealRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        copy(secret, into: &request.pair_secret)
        copy(pairKey, into: &request.pair_key)
        copy(nonce, into: &request.nonce)
        defer { zero(&request) }
        var output = ScAuthSealedPairSecretV1()
        output.struct_size = UInt32(MemoryLayout<ScAuthSealedPairSecretV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_auth_pair_secret_seal_v1(&request, &output)
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        return data(output.sealed_secret)
    }

    public static func openPairSecret(
        sealed: Data, pairKey: Data, nonce: Data
    ) throws -> Data {
        guard sealed.count == Int(SC_AUTH_SEALED_SECRET_BYTES),
              pairKey.count == Int(SC_AUTH_PAIR_KEY_BYTES),
              nonce.count == Int(SC_AUTH_AEAD_NONCE_BYTES) else {
            throw IPadAuthError.invalidValue
        }
        var request = ScAuthOpenRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthOpenRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        copy(sealed, into: &request.sealed_secret); copy(pairKey, into: &request.pair_key)
        copy(nonce, into: &request.nonce)
        defer { zero(&request) }
        var output = ScAuthPairSecretV1()
        output.struct_size = UInt32(MemoryLayout<ScAuthPairSecretV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_auth_pair_secret_open_v1(&request, &output)
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        defer { zero(&output) }
        return data(output.pair_secret)
    }

    public static func createProof(
        secret: Data, nonce: Data, prover: String, verifier: String
    ) throws -> Data {
        let proverBytes = Data(prover.utf8), verifierBytes = Data(verifier.utf8)
        guard secret.count == Int(SC_AUTH_PAIR_SECRET_BYTES),
              nonce.count == Int(SC_AUTH_NONCE_BYTES), validIdentity(proverBytes),
              validIdentity(verifierBytes) else { throw IPadAuthError.invalidValue }
        var request = ScAuthProofCreateRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthProofCreateRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        request.prover_id_length = UInt32(proverBytes.count)
        request.verifier_id_length = UInt32(verifierBytes.count)
        copy(secret, into: &request.pair_secret); copy(nonce, into: &request.nonce)
        copy(proverBytes, into: &request.prover_id); copy(verifierBytes, into: &request.verifier_id)
        defer { zero(&request) }
        var output = ScAuthProofV1()
        output.struct_size = UInt32(MemoryLayout<ScAuthProofV1>.size)
        output.api_version = UInt32(SC_API_VERSION_V1)
        let status = sc_auth_proof_create_v1(&request, &output)
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        return data(output.proof)
    }

    public static func verifyProof(
        _ proof: Data, secret: Data, nonce: Data, prover: String, verifier: String
    ) throws -> Bool {
        let proverBytes = Data(prover.utf8), verifierBytes = Data(verifier.utf8)
        guard proof.count == Int(SC_AUTH_PROOF_BYTES),
              secret.count == Int(SC_AUTH_PAIR_SECRET_BYTES),
              nonce.count == Int(SC_AUTH_NONCE_BYTES), validIdentity(proverBytes),
              validIdentity(verifierBytes) else { throw IPadAuthError.invalidValue }
        var request = ScAuthProofVerifyRequestV1()
        request.struct_size = UInt32(MemoryLayout<ScAuthProofVerifyRequestV1>.size)
        request.api_version = UInt32(SC_API_VERSION_V1)
        request.prover_id_length = UInt32(proverBytes.count)
        request.verifier_id_length = UInt32(verifierBytes.count)
        copy(secret, into: &request.pair_secret); copy(nonce, into: &request.nonce)
        copy(proverBytes, into: &request.prover_id); copy(verifierBytes, into: &request.verifier_id)
        copy(proof, into: &request.proof)
        defer { zero(&request) }
        let status = sc_auth_proof_verify_v1(&request)
        if status == SC_AUTHENTICATION_FAILED { return false }
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        return true
    }

    public static func encode(_ message: IPadAuthWireMessage) throws -> Data {
        var value = ScAuthWireMessageV1()
        value.struct_size = UInt32(MemoryLayout<ScAuthWireMessageV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        switch message {
        case .auth(let proof, let challenge):
            guard proof.count == 32, challenge.count == 32 else { throw IPadAuthError.invalidValue }
            value.kind = UInt8(SC_AUTH_WIRE_KIND_AUTH)
            copy(proof, into: &value.proof); copy(challenge, into: &value.challenge)
        case .authAck(let proof):
            guard proof.count == 32 else { throw IPadAuthError.invalidValue }
            value.kind = UInt8(SC_AUTH_WIRE_KIND_AUTH_ACK); copy(proof, into: &value.proof)
        case .pairSecret(let sealed, let salt, let nonce):
            guard sealed.count == 48, salt.count == 16, nonce.count == 12 else {
                throw IPadAuthError.invalidValue
            }
            value.kind = UInt8(SC_AUTH_WIRE_KIND_PAIR_SECRET)
            copy(sealed, into: &value.sealed_secret); copy(salt, into: &value.pairing_salt)
            copy(nonce, into: &value.aead_nonce)
        }
        var needed = 0
        guard sc_auth_wire_encode_v1(&value, nil, 0, &needed) == SC_BUFFER_TOO_SMALL,
              needed > 0 else { throw IPadAuthError.invalidValue }
        var output = Data(count: needed), written = needed
        let status = output.withUnsafeMutableBytes {
            sc_auth_wire_encode_v1(&value, $0.bindMemory(to: UInt8.self).baseAddress,
                                   $0.count, &written)
        }
        guard status == SC_OK, written == needed else { throw IPadAuthError.coreFailure(status) }
        return output
    }

    public static func decode(_ payload: Data) throws -> IPadAuthWireMessage {
        var value = ScAuthWireMessageV1()
        value.struct_size = UInt32(MemoryLayout<ScAuthWireMessageV1>.size)
        value.api_version = UInt32(SC_API_VERSION_V1)
        let status = payload.withUnsafeBytes {
            sc_auth_wire_decode_v1($0.bindMemory(to: UInt8.self).baseAddress, $0.count, &value)
        }
        guard status == SC_OK else { throw IPadAuthError.coreFailure(status) }
        switch Int(value.kind) {
        case SC_AUTH_WIRE_KIND_AUTH: return .auth(proof: data(value.proof), challenge: data(value.challenge))
        case SC_AUTH_WIRE_KIND_AUTH_ACK: return .authAck(proof: data(value.proof))
        case SC_AUTH_WIRE_KIND_PAIR_SECRET:
            return .pairSecret(sealed: data(value.sealed_secret), salt: data(value.pairing_salt),
                               nonce: data(value.aead_nonce))
        default: throw IPadAuthError.invalidValue
        }
    }

    private static func validIdentity(_ value: Data) -> Bool {
        !value.isEmpty && value.count <= Int(SC_AUTH_MAX_PEER_ID_BYTES)
    }

    private static func copy<T>(_ source: Data, into destination: inout T) {
        withUnsafeMutableBytes(of: &destination) { output in
            precondition(source.count <= output.count)
            output.copyBytes(from: source)
        }
    }

    private static func data<T>(_ value: T) -> Data { withUnsafeBytes(of: value) { Data($0) } }
    private static func zero<T>(_ value: inout T) {
        _ = withUnsafeMutableBytes(of: &value) {
            $0.initializeMemory(as: UInt8.self, repeating: 0)
        }
    }
}
