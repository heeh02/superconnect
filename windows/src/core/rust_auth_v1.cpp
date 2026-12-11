#include "core/rust_auth_v1.hpp"

#include "superconnect_auth_v1.h"

#include <algorithm>
#include <cstring>

namespace superconnect {
namespace {

void zeroize(void* value, std::size_t size) noexcept {
    auto* cursor = static_cast<volatile std::uint8_t*>(value);
    while (size > 0) {
        *cursor++ = 0;
        --size;
    }
}

template<typename Value>
class ScopedZero final {
public:
    explicit ScopedZero(Value& value) noexcept : value_(&value) {}
    ScopedZero(const ScopedZero&) = delete;
    ScopedZero& operator=(const ScopedZero&) = delete;
    ~ScopedZero() { zeroize(value_, sizeof(Value)); }

private:
    Value* value_;
};

RustAuthV1Status status(ScStatus value) noexcept {
    if (value == SC_OK) return RustAuthV1Status::success;
    if (value == SC_AUTHENTICATION_FAILED) {
        return RustAuthV1Status::authenticationFailed;
    }
    if (value == SC_INVALID_ARGUMENT || value == SC_UNSUPPORTED_VERSION) {
        return RustAuthV1Status::invalidArgument;
    }
    return RustAuthV1Status::internalError;
}

template<std::size_t Size>
bool copy_exact(std::span<const std::uint8_t> source, std::uint8_t (&destination)[Size]) noexcept {
    if (source.size() != Size) return false;
    std::copy(source.begin(), source.end(), destination);
    return true;
}

bool copy_peer(
    std::string_view source,
    std::uint8_t (&destination)[SC_AUTH_MAX_PEER_ID_BYTES],
    std::uint32_t& length
) noexcept {
    if (source.empty() || source.size() > SC_AUTH_MAX_PEER_ID_BYTES) return false;
    std::copy(source.begin(), source.end(), destination);
    length = static_cast<std::uint32_t>(source.size());
    return true;
}

template<std::size_t Size>
RustAuthV1BytesResult<Size> failed(RustAuthV1Status value) noexcept {
    return {.status = value, .bytes = {}};
}

}  // namespace

bool RustAuthV1::runtime_available() noexcept {
    // Besides checking fail-closed semantics, these direct calls force every auth_v1 symbol into the
    // final product link. A partial or stale Rust archive therefore fails at link time.
    return sc_auth_peer_id_validate_v1(nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_proof_create_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_proof_verify_v1(nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_p256_public_from_private_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_pair_key_derive_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_pair_secret_seal_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT
        && sc_auth_pair_secret_open_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT;
}

bool RustAuthV1::validate_peer_id(std::string_view peerId) noexcept {
    ScAuthPeerIdV1 input{};
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_peer(peerId, input.bytes, input.length)) return false;
    return sc_auth_peer_id_validate_v1(&input) == SC_OK;
}

RustAuthV1BytesResult<32> RustAuthV1::create_proof(
    std::span<const std::uint8_t> pairSecret,
    std::string_view proverId,
    std::string_view verifierId,
    std::span<const std::uint8_t> nonce
) noexcept {
    ScAuthProofCreateRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(pairSecret, input.pair_secret)
        || !copy_exact(nonce, input.nonce)
        || !copy_peer(proverId, input.prover_id, input.prover_id_length)
        || !copy_peer(verifierId, input.verifier_id, input.verifier_id_length)) {
        return failed<32>(RustAuthV1Status::invalidArgument);
    }
    ScAuthProofV1 output{};
    ScopedZero outputZero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    const RustAuthV1Status result = status(sc_auth_proof_create_v1(&input, &output));
    if (result != RustAuthV1Status::success) return failed<32>(result);
    RustAuthV1BytesResult<32> value{.status = result};
    std::copy(std::begin(output.proof), std::end(output.proof), value.bytes.begin());
    return value;
}

RustAuthV1Status RustAuthV1::verify_proof(
    std::span<const std::uint8_t> proof,
    std::span<const std::uint8_t> pairSecret,
    std::string_view proverId,
    std::string_view verifierId,
    std::span<const std::uint8_t> nonce
) noexcept {
    ScAuthProofVerifyRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(proof, input.proof)
        || !copy_exact(pairSecret, input.pair_secret)
        || !copy_exact(nonce, input.nonce)
        || !copy_peer(proverId, input.prover_id, input.prover_id_length)
        || !copy_peer(verifierId, input.verifier_id, input.verifier_id_length)) {
        return RustAuthV1Status::invalidArgument;
    }
    return status(sc_auth_proof_verify_v1(&input));
}

RustAuthV1BytesResult<65> RustAuthV1::public_key(
    std::span<const std::uint8_t> privateScalar
) noexcept {
    ScAuthP256PrivateRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(privateScalar, input.private_scalar)) {
        return failed<65>(RustAuthV1Status::invalidArgument);
    }
    ScAuthP256PublicKeyV1 output{};
    ScopedZero outputZero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    const RustAuthV1Status result = status(
        sc_auth_p256_public_from_private_v1(&input, &output));
    if (result != RustAuthV1Status::success) return failed<65>(result);
    RustAuthV1BytesResult<65> value{.status = result};
    std::copy(std::begin(output.public_key), std::end(output.public_key), value.bytes.begin());
    return value;
}

RustAuthV1BytesResult<32> RustAuthV1::derive_pair_key(
    std::span<const std::uint8_t> privateScalar,
    std::span<const std::uint8_t> peerPublicKey,
    std::span<const std::uint8_t> pairingSalt
) noexcept {
    ScAuthPairKeyDeriveRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(privateScalar, input.private_scalar)
        || !copy_exact(peerPublicKey, input.peer_public_key)
        || !copy_exact(pairingSalt, input.pairing_salt)) {
        return failed<32>(RustAuthV1Status::invalidArgument);
    }
    ScAuthPairKeyV1 output{};
    ScopedZero outputZero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    const RustAuthV1Status result = status(sc_auth_pair_key_derive_v1(&input, &output));
    if (result != RustAuthV1Status::success) return failed<32>(result);
    RustAuthV1BytesResult<32> value{.status = result};
    std::copy(std::begin(output.pair_key), std::end(output.pair_key), value.bytes.begin());
    return value;
}

RustAuthV1BytesResult<48> RustAuthV1::seal_pair_secret(
    std::span<const std::uint8_t> pairSecret,
    std::span<const std::uint8_t> pairKey,
    std::span<const std::uint8_t> nonce
) noexcept {
    ScAuthSealRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(pairSecret, input.pair_secret)
        || !copy_exact(pairKey, input.pair_key)
        || !copy_exact(nonce, input.nonce)) {
        return failed<48>(RustAuthV1Status::invalidArgument);
    }
    ScAuthSealedPairSecretV1 output{};
    ScopedZero outputZero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    const RustAuthV1Status result = status(sc_auth_pair_secret_seal_v1(&input, &output));
    if (result != RustAuthV1Status::success) return failed<48>(result);
    RustAuthV1BytesResult<48> value{.status = result};
    std::copy(std::begin(output.sealed_secret), std::end(output.sealed_secret), value.bytes.begin());
    return value;
}

RustAuthV1BytesResult<32> RustAuthV1::open_pair_secret(
    std::span<const std::uint8_t> sealedSecret,
    std::span<const std::uint8_t> pairKey,
    std::span<const std::uint8_t> nonce
) noexcept {
    ScAuthOpenRequestV1 input{};
    ScopedZero inputZero(input);
    input.struct_size = sizeof(input);
    input.api_version = SC_API_VERSION_V1;
    if (!copy_exact(sealedSecret, input.sealed_secret)
        || !copy_exact(pairKey, input.pair_key)
        || !copy_exact(nonce, input.nonce)) {
        return failed<32>(RustAuthV1Status::invalidArgument);
    }
    ScAuthPairSecretV1 output{};
    ScopedZero outputZero(output);
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    const RustAuthV1Status result = status(sc_auth_pair_secret_open_v1(&input, &output));
    if (result != RustAuthV1Status::success) return failed<32>(result);
    RustAuthV1BytesResult<32> value{.status = result};
    std::copy(std::begin(output.pair_secret), std::end(output.pair_secret), value.bytes.begin());
    return value;
}

}  // namespace superconnect
