#include "CoreAuthActiveBridge.h"

#include <algorithm>
#include <cstddef>
#include <iterator>

namespace superconnect::auth {
namespace {

template<typename Value>
class ScopedZero final {
public:
    explicit ScopedZero(Value& value) : value_(&value) {}
    ScopedZero(const ScopedZero&) = delete;
    ScopedZero& operator=(const ScopedZero&) = delete;
    ~ScopedZero() { SecureZero(value_, sizeof(Value)); }

private:
    Value* value_;
};

bool CopyPeer(std::string_view source,
              uint8_t (&destination)[SC_AUTH_MAX_PEER_ID_BYTES],
              uint32_t* length) {
    if (length == nullptr || source.empty() || source.size() > SC_AUTH_MAX_PEER_ID_BYTES) {
        return false;
    }
    std::copy(source.begin(), source.end(), destination);
    *length = static_cast<uint32_t>(source.size());
    return true;
}

template<size_t Size>
void CopyBytes(const std::array<uint8_t, Size>& source, uint8_t (&destination)[Size]) {
    std::copy(source.begin(), source.end(), destination);
}

template<size_t Size>
void CopyBytes(const uint8_t (&source)[Size], std::array<uint8_t, Size>* destination) {
    std::copy(std::begin(source), std::end(source), destination->begin());
}

bool RuntimeAvailable() {
    return sc_auth_peer_id_validate_v1(nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_proof_create_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_proof_verify_v1(nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_p256_public_from_private_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_pair_key_derive_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_pair_secret_seal_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_auth_pair_secret_open_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT;
}

} // namespace

void SecureZero(void* value, std::size_t size) {
    auto* cursor = static_cast<volatile uint8_t*>(value);
    while (size != 0) {
        *cursor++ = 0;
        --size;
    }
}

ScStatus ValidatePeerId(std::string_view peer_id) {
    ScAuthPeerIdV1 input = {};
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!CopyPeer(peer_id, input.bytes, &input.length)) return SC_INVALID_ARGUMENT;
    return sc_auth_peer_id_validate_v1(&input);
}

ScStatus CreateProof(const PairSecret& secret, std::string_view prover_id,
                     std::string_view verifier_id, const AuthNonce& nonce,
                     AuthProof* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScAuthProofCreateRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!CopyPeer(prover_id, input.prover_id, &input.prover_id_length) ||
        !CopyPeer(verifier_id, input.verifier_id, &input.verifier_id_length)) {
        return SC_INVALID_ARGUMENT;
    }
    CopyBytes(secret, input.pair_secret);
    CopyBytes(nonce, input.nonce);
    ScAuthProofV1 result = {};
    ScopedZero result_zero(result);
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_auth_proof_create_v1(&input, &result);
    if (status == SC_OK) CopyBytes(result.proof, output);
    return status;
}

ScStatus VerifyProof(const AuthProof& proof, const PairSecret& secret,
                     std::string_view prover_id, std::string_view verifier_id,
                     const AuthNonce& nonce) {
    ScAuthProofVerifyRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!CopyPeer(prover_id, input.prover_id, &input.prover_id_length) ||
        !CopyPeer(verifier_id, input.verifier_id, &input.verifier_id_length)) {
        return SC_INVALID_ARGUMENT;
    }
    CopyBytes(proof, input.proof);
    CopyBytes(secret, input.pair_secret);
    CopyBytes(nonce, input.nonce);
    return sc_auth_proof_verify_v1(&input);
}

ScStatus DerivePublicKey(const PrivateScalar& private_scalar, PublicKey* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScAuthP256PrivateRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    CopyBytes(private_scalar, input.private_scalar);
    ScAuthP256PublicKeyV1 result = {};
    ScopedZero result_zero(result);
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_auth_p256_public_from_private_v1(&input, &result);
    if (status == SC_OK) CopyBytes(result.public_key, output);
    return status;
}

ScStatus DerivePairKey(const PrivateScalar& private_scalar, const PublicKey& peer_public,
                       const PairingSalt& salt, PairKey* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScAuthPairKeyDeriveRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    CopyBytes(private_scalar, input.private_scalar);
    CopyBytes(peer_public, input.peer_public_key);
    CopyBytes(salt, input.pairing_salt);
    ScAuthPairKeyV1 result = {};
    ScopedZero result_zero(result);
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_auth_pair_key_derive_v1(&input, &result);
    if (status == SC_OK) CopyBytes(result.pair_key, output);
    return status;
}

ScStatus SealPairSecret(const PairSecret& secret, const PairKey& key,
                        const AeadNonce& nonce, SealedPairSecret* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScAuthSealRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    CopyBytes(secret, input.pair_secret);
    CopyBytes(key, input.pair_key);
    CopyBytes(nonce, input.nonce);
    ScAuthSealedPairSecretV1 result = {};
    ScopedZero result_zero(result);
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_auth_pair_secret_seal_v1(&input, &result);
    if (status == SC_OK) CopyBytes(result.sealed_secret, output);
    return status;
}

ScStatus OpenPairSecret(const SealedPairSecret& sealed, const PairKey& key,
                        const AeadNonce& nonce, PairSecret* output) {
    if (output == nullptr) return SC_INVALID_ARGUMENT;
    ScAuthOpenRequestV1 input = {};
    ScopedZero input_zero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    CopyBytes(sealed, input.sealed_secret);
    CopyBytes(key, input.pair_key);
    CopyBytes(nonce, input.nonce);
    ScAuthPairSecretV1 result = {};
    ScopedZero result_zero(result);
    result.struct_size = sizeof(result);
    result.api_version = SC_API_VERSION_V1;
    const ScStatus status = sc_auth_pair_secret_open_v1(&input, &result);
    if (status == SC_OK) CopyBytes(result.pair_secret, output);
    return status;
}

} // namespace superconnect::auth

extern "C" uint32_t sc_harmony_auth_active_marker_v1(void) {
    return superconnect::auth::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
