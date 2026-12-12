#include "win/cng_source_authenticator.hpp"

#ifdef _WIN32

#include "core/rust_auth_v1.hpp"

#include <windows.h>

#include <bcrypt.h>

#include <algorithm>
#include <utility>

namespace superconnect {
namespace {

void wipe(std::span<std::uint8_t> bytes) noexcept {
    if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
}

bool random_bytes(std::span<std::uint8_t> output) noexcept {
    return !output.empty() && BCRYPT_SUCCESS(BCryptGenRandom(
        nullptr, output.data(), static_cast<ULONG>(output.size()),
        BCRYPT_USE_SYSTEM_PREFERRED_RNG));
}

}  // namespace

CngSourceAuthenticator::CngSourceAuthenticator(
    std::string windowsPeerId,
    std::filesystem::path credentialDirectory
) : windowsPeerId_(std::move(windowsPeerId)),
    store_(std::move(credentialDirectory)) {
    rustAuthReady_ = RustAuthV1::runtime_available()
        && RustAuthV1::validate_peer_id(windowsPeerId_);
}

CngSourceAuthenticator::~CngSourceAuthenticator() { reset(); }

bool CngSourceAuthenticator::ensure_enrollment_key() noexcept {
    if (localKeyReady_ || !rustAuthReady_) return localKeyReady_;
    for (std::size_t attempt = 0; attempt < 8; ++attempt) {
        if (!random_bytes(localPrivateKey_)) return false;
        const auto publicKey = RustAuthV1::public_key(localPrivateKey_);
        if (publicKey) {
            localPublicKey_ = publicKey.bytes;
            localKeyReady_ = true;
            return true;
        }
    }
    wipe(localPrivateKey_);
    return false;
}

std::optional<std::array<std::uint8_t, 65>>
CngSourceAuthenticator::local_enrollment_public_key() {
    if (!ensure_enrollment_key()) return std::nullopt;
    return localPublicKey_;
}

SourceAuthenticator::CredentialState CngSourceAuthenticator::load_credential(
    std::string_view peerId
) {
    clear_active();
    if (!rustAuthReady_ || !RustAuthV1::validate_peer_id(peerId)) {
        return CredentialState::unavailable;
    }
    auto result = store_.load(peerId);
    if (result.state == WindowsPeerSecretStore::LoadState::missing) {
        return CredentialState::missing;
    }
    if (result.state != WindowsPeerSecretStore::LoadState::present
        || result.bytes.size() != SC_AUTH_PAIR_SECRET_BYTES) {
        wipe(result.bytes);
        return CredentialState::unavailable;
    }
    activePeerId_ = peerId;
    activeSecret_ = std::move(result.bytes);
    candidateCredential_ = false;
    return CredentialState::present;
}

bool CngSourceAuthenticator::open_enrollment(
    std::string_view peerId,
    std::span<const std::uint8_t> peerPublicKey,
    std::span<const std::uint8_t> sealedSecret,
    std::span<const std::uint8_t> salt,
    std::span<const std::uint8_t> aeadNonce
) {
    clear_active();
    if (!ensure_enrollment_key() || !RustAuthV1::validate_peer_id(peerId)
        || peerPublicKey.size() != SC_AUTH_P256_PUBLIC_BYTES
        || sealedSecret.size() != SC_AUTH_SEALED_SECRET_BYTES
        || salt.size() != SC_AUTH_PAIRING_SALT_BYTES
        || aeadNonce.size() != SC_AUTH_AEAD_NONCE_BYTES) return false;
    auto pairKey = RustAuthV1::derive_pair_key(localPrivateKey_, peerPublicKey, salt);
    if (!pairKey) {
        wipe(pairKey.bytes);
        return false;
    }
    auto secret = RustAuthV1::open_pair_secret(sealedSecret, pairKey.bytes, aeadNonce);
    wipe(pairKey.bytes);
    if (!secret) {
        wipe(secret.bytes);
        return false;
    }
    activePeerId_ = peerId;
    activeSecret_.assign(secret.bytes.begin(), secret.bytes.end());
    wipe(secret.bytes);
    candidateCredential_ = true;
    return true;
}

std::optional<SourceAuthenticator::AuthProof> CngSourceAuthenticator::create_auth_proof(
    std::string_view peerId,
    std::span<const std::uint8_t> responderChallenge
) {
    if (!active_for(peerId) || responderChallenge.size() != SC_AUTH_NONCE_BYTES
        || !ensure_enrollment_key()) return std::nullopt;
    auto proof = RustAuthV1::create_proof(
        activeSecret_, windowsPeerId_, peerId, responderChallenge);
    if (!proof) {
        wipe(proof.bytes);
        return std::nullopt;
    }
    if (!random_bytes(initiatorChallenge_)) {
        wipe(proof.bytes);
        return std::nullopt;
    }
    std::copy(responderChallenge.begin(), responderChallenge.end(), responderChallenge_.begin());
    responderChallengeReady_ = true;
    initiatorChallengeReady_ = true;
    AuthProof result{.proof = proof.bytes, .localChallenge = initiatorChallenge_};
    wipe(proof.bytes);
    return result;
}

bool CngSourceAuthenticator::verify_mutual_proof(
    std::string_view peerId,
    std::span<const std::uint8_t> localChallenge,
    std::span<const std::uint8_t> proof
) {
    return active_for(peerId) && initiatorChallengeReady_
        && localChallenge.size() == SC_AUTH_NONCE_BYTES
        && std::equal(localChallenge.begin(), localChallenge.end(), initiatorChallenge_.begin())
        && proof.size() == SC_AUTH_PROOF_BYTES
        && RustAuthV1::verify_proof(
               proof, activeSecret_, peerId, windowsPeerId_, localChallenge)
            == RustAuthV1Status::success;
}

std::optional<RustSecureRecordMaterial> CngSourceAuthenticator::record_material(
    std::string_view peerId
) {
    if (!active_for(peerId) || !responderChallengeReady_ || !initiatorChallengeReady_) {
        return std::nullopt;
    }
    RustSecureRecordMaterial result{};
    std::copy(activeSecret_.begin(), activeSecret_.end(), result.pairSecret.begin());
    result.responderChallenge = responderChallenge_;
    result.initiatorChallenge = initiatorChallenge_;
    return result;
}

bool CngSourceAuthenticator::write_credential(std::string_view peerId) {
    if (!active_for(peerId) || !candidateCredential_) return false;
    const bool stored = store_.store(peerId, activeSecret_);
    if (stored) candidateCredential_ = false;
    return stored;
}

bool CngSourceAuthenticator::active_for(std::string_view peerId) const noexcept {
    return rustAuthReady_ && peerId == activePeerId_ && activeSecret_.size() == 32
        && RustAuthV1::validate_peer_id(peerId);
}

void CngSourceAuthenticator::clear_active() noexcept {
    wipe(activeSecret_);
    activeSecret_.clear();
    activePeerId_.clear();
    responderChallenge_.fill(0);
    initiatorChallenge_.fill(0);
    responderChallengeReady_ = false;
    initiatorChallengeReady_ = false;
    candidateCredential_ = false;
}

void CngSourceAuthenticator::reset() noexcept {
    clear_active();
    wipe(localPrivateKey_);
    localPublicKey_.fill(0);
    localKeyReady_ = false;
}

}  // namespace superconnect

#endif
