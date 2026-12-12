#include "win/cng_receiver_authenticator.hpp"

#ifdef _WIN32

#include "core/rust_auth_v1.hpp"

#include <windows.h>

#include <bcrypt.h>

#include <algorithm>
#include <array>
#include <filesystem>
#include <optional>
#include <utility>

namespace superconnect {
namespace {

constexpr std::size_t kPrivateScalarAttempts = 8;

void wipe(std::span<std::uint8_t> bytes) noexcept {
    if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
}

template<std::size_t Size>
class ScopedArrayWipe final {
public:
    explicit ScopedArrayWipe(std::array<std::uint8_t, Size>& value) noexcept : value_(&value) {}
    ScopedArrayWipe(const ScopedArrayWipe&) = delete;
    ScopedArrayWipe& operator=(const ScopedArrayWipe&) = delete;
    ~ScopedArrayWipe() { wipe(*value_); }

private:
    std::array<std::uint8_t, Size>* value_;
};

template<std::size_t Size>
bool random_array(std::array<std::uint8_t, Size>& output) noexcept {
    return BCRYPT_SUCCESS(BCryptGenRandom(
        nullptr, output.data(), static_cast<ULONG>(output.size()),
        BCRYPT_USE_SYSTEM_PREFERRED_RNG));
}

}  // namespace

CngReceiverAuthenticator::CngReceiverAuthenticator(
    std::string windowsPeerId,
    ApprovalCallback approve,
    std::filesystem::path credentialDirectory
) : windowsPeerId_(std::move(windowsPeerId)),
    store_(std::move(credentialDirectory)),
    approve_(std::move(approve)) {
    // This is deliberately a hard product dependency. runtime_available references every auth_v1
    // symbol, so a missing or partial Rust archive fails at link time; an ABI mismatch fails closed.
    rustAuthReady_ = RustAuthV1::runtime_available()
        && RustAuthV1::validate_peer_id(windowsPeerId_);
}

CngReceiverAuthenticator::~CngReceiverAuthenticator() {
    reset();
}

CngReceiverAuthenticator::CredentialState CngReceiverAuthenticator::load_credential(
    std::string_view peerId
) {
    reset();
    if (!rustAuthReady_ || !RustAuthV1::validate_peer_id(peerId)) {
        return CredentialState::unavailable;
    }
    auto existing = store_.load(peerId);
    if (existing.state == WindowsPeerSecretStore::LoadState::missing) return CredentialState::missing;
    if (existing.state != WindowsPeerSecretStore::LoadState::present
        || existing.bytes.size() != SC_AUTH_PAIR_SECRET_BYTES) {
        wipe(existing.bytes);
        return CredentialState::unavailable;
    }
    activePeerId_ = peerId;
    activeSecret_ = std::move(existing.bytes);
    return CredentialState::present;
}

bool CngReceiverAuthenticator::approve_enrollment(
    std::string_view peerId,
    std::string_view deviceName
) {
    return rustAuthReady_ && RustAuthV1::validate_peer_id(peerId)
        && approve_ && approve_(peerId, deviceName);
}

std::optional<AuthChallenge> CngReceiverAuthenticator::prepare_enrollment(
    std::string_view peerId,
    std::span<const std::uint8_t> peerEphemeralPublicKey
) {
    reset();
    if (!rustAuthReady_ || !RustAuthV1::validate_peer_id(peerId)
        || peerEphemeralPublicKey.size() != 65) return std::nullopt;

    std::array<std::uint8_t, 32> privateScalar{};
    ScopedArrayWipe privateScalarWipe(privateScalar);
    RustAuthV1BytesResult<65> publicKey;
    for (std::size_t attempt = 0; attempt < kPrivateScalarAttempts; ++attempt) {
        if (!random_array(privateScalar)) return std::nullopt;
        publicKey = RustAuthV1::public_key(privateScalar);
        if (publicKey) break;
    }
    if (!publicKey) return std::nullopt;

    std::array<std::uint8_t, 32> secret{};
    ScopedArrayWipe secretWipe(secret);
    std::array<std::uint8_t, 32> challengeNonce{};
    std::array<std::uint8_t, 16> salt{};
    std::array<std::uint8_t, 12> aeadNonce{};
    if (!random_array(secret) || !random_array(challengeNonce)
        || !random_array(salt) || !random_array(aeadNonce)) {
        return std::nullopt;
    }

    auto pairKey = RustAuthV1::derive_pair_key(privateScalar, peerEphemeralPublicKey, salt);
    ScopedArrayWipe pairKeyWipe(pairKey.bytes);
    if (!pairKey) return std::nullopt;
    auto encrypted = RustAuthV1::seal_pair_secret(secret, pairKey.bytes, aeadNonce);
    if (!encrypted) return std::nullopt;

    activePeerId_ = peerId;
    activeSecret_.assign(secret.begin(), secret.end());
    responderChallenge_ = challengeNonce;
    responderChallengeReady_ = true;
    initiatorChallengeReady_ = false;
    candidateCredential_ = true;
    return AuthChallenge{
        .enrollment = true,
        .ephemeralPublicKey = publicKey.bytes,
        .nonce = challengeNonce,
        .encryptedSecret = encrypted.bytes,
        .salt = salt,
        .aeadNonce = aeadNonce,
    };
}

std::optional<AuthChallenge> CngReceiverAuthenticator::generate_challenge(
    std::string_view peerId
) {
    if (!active_for(peerId)) return std::nullopt;
    std::array<std::uint8_t, 32> challengeNonce{};
    if (!random_array(challengeNonce)) return std::nullopt;
    responderChallenge_ = challengeNonce;
    responderChallengeReady_ = true;
    initiatorChallengeReady_ = false;
    return AuthChallenge{
        .enrollment = false,
        .nonce = challengeNonce,
    };
}

bool CngReceiverAuthenticator::verify_peer(
    std::string_view peerId,
    std::span<const std::uint8_t> nonce,
    std::span<const std::uint8_t> proof
) {
    if (!active_for(peerId) || nonce.size() != SC_AUTH_NONCE_BYTES
        || proof.size() != SC_AUTH_PROOF_BYTES) {
        return false;
    }
    return RustAuthV1::verify_proof(
        proof, activeSecret_, peerId, windowsPeerId_, nonce
    ) == RustAuthV1Status::success;
}

std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>>
CngReceiverAuthenticator::create_mutual_proof(
    std::string_view peerId,
    std::span<const std::uint8_t> peerNonce
) {
    if (!active_for(peerId) || peerNonce.size() != SC_AUTH_NONCE_BYTES) return std::nullopt;
    auto acknowledgement = RustAuthV1::create_proof(
        activeSecret_, windowsPeerId_, peerId, peerNonce);
    if (!acknowledgement) return std::nullopt;
    std::copy(peerNonce.begin(), peerNonce.end(), initiatorChallenge_.begin());
    initiatorChallengeReady_ = true;
    return acknowledgement.bytes;
}

std::optional<RustSecureRecordMaterial> CngReceiverAuthenticator::record_material(
    std::string_view peerId
) {
    if (!active_for(peerId) || !responderChallengeReady_ || !initiatorChallengeReady_) {
        return std::nullopt;
    }
    RustSecureRecordMaterial material{};
    std::copy(activeSecret_.begin(), activeSecret_.end(), material.pairSecret.begin());
    material.responderChallenge = responderChallenge_;
    material.initiatorChallenge = initiatorChallenge_;
    return material;
}

bool CngReceiverAuthenticator::write_credential(std::string_view peerId) {
    return active_for(peerId) && candidateCredential_
        && store_.store(peerId, activeSecret_);
}

bool CngReceiverAuthenticator::active_for(std::string_view peerId) const noexcept {
    return rustAuthReady_ && peerId == activePeerId_ && activeSecret_.size() == 32
        && RustAuthV1::validate_peer_id(peerId);
}

void CngReceiverAuthenticator::reset() noexcept {
    wipe(activeSecret_);
    activeSecret_.clear();
    activePeerId_.clear();
    responderChallenge_.fill(0);
    initiatorChallenge_.fill(0);
    responderChallengeReady_ = false;
    initiatorChallengeReady_ = false;
    candidateCredential_ = false;
}

}  // namespace superconnect

#endif
