#pragma once

#include "superconnect_auth_v1.h"

#include <array>
#include <cstddef>
#include <cstdint>
#include <string_view>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_AUTH_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_AUTH_EXPORT
#endif

extern "C" SC_HARMONY_AUTH_EXPORT uint32_t sc_harmony_auth_active_marker_v1(void);

namespace superconnect::auth {

using PairSecret = std::array<uint8_t, SC_AUTH_PAIR_SECRET_BYTES>;
using AuthNonce = std::array<uint8_t, SC_AUTH_NONCE_BYTES>;
using AuthProof = std::array<uint8_t, SC_AUTH_PROOF_BYTES>;
using PrivateScalar = std::array<uint8_t, SC_AUTH_P256_PRIVATE_BYTES>;
using PublicKey = std::array<uint8_t, SC_AUTH_P256_PUBLIC_BYTES>;
using PairingSalt = std::array<uint8_t, SC_AUTH_PAIRING_SALT_BYTES>;
using AeadNonce = std::array<uint8_t, SC_AUTH_AEAD_NONCE_BYTES>;
using PairKey = std::array<uint8_t, SC_AUTH_PAIR_KEY_BYTES>;
using SealedPairSecret = std::array<uint8_t, SC_AUTH_SEALED_SECRET_BYTES>;

ScStatus ValidatePeerId(std::string_view peer_id);
ScStatus CreateProof(const PairSecret& secret, std::string_view prover_id,
                     std::string_view verifier_id, const AuthNonce& nonce,
                     AuthProof* output);
ScStatus VerifyProof(const AuthProof& proof, const PairSecret& secret,
                     std::string_view prover_id, std::string_view verifier_id,
                     const AuthNonce& nonce);
ScStatus DerivePublicKey(const PrivateScalar& private_scalar, PublicKey* output);
ScStatus DerivePairKey(const PrivateScalar& private_scalar, const PublicKey& peer_public,
                       const PairingSalt& salt, PairKey* output);
ScStatus SealPairSecret(const PairSecret& secret, const PairKey& key,
                        const AeadNonce& nonce, SealedPairSecret* output);
ScStatus OpenPairSecret(const SealedPairSecret& sealed, const PairKey& key,
                        const AeadNonce& nonce, PairSecret* output);

void SecureZero(void* value, std::size_t size);

} // namespace superconnect::auth

#undef SC_HARMONY_AUTH_EXPORT
