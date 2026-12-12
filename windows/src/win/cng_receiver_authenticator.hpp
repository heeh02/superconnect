#pragma once

#ifdef _WIN32

#include "core/receiver_session.hpp"
#include "win/windows_peer_secret_store.hpp"

#include <functional>
#include <filesystem>
#include <span>
#include <string>
#include <vector>

namespace superconnect {

/// SC-AUTH-v1 Windows implementation:
/// - Rust auth_v1 ABI: PeerId, proof, P-256 ECDH/HKDF and AES-GCM
/// - BCrypt: CSPRNG and ephemeral private-scalar generation only
/// - DPAPI: per-peer 32-byte secret at rest under the current Windows user
class CngReceiverAuthenticator final : public ReceiverAuthenticator {
public:
    using ApprovalCallback =
        std::function<bool(std::string_view peerId, std::string_view deviceName)>;

    CngReceiverAuthenticator(
        std::string windowsPeerId,
        ApprovalCallback approve,
        std::filesystem::path credentialDirectory = {}
    );
    ~CngReceiverAuthenticator() override;

    CredentialState load_credential(std::string_view peerId) override;
    bool approve_enrollment(
        std::string_view peerId,
        std::string_view deviceName
    ) override;
    std::optional<AuthChallenge> prepare_enrollment(
        std::string_view peerId,
        std::span<const std::uint8_t> peerEphemeralPublicKey
    ) override;
    std::optional<AuthChallenge> generate_challenge(std::string_view peerId) override;
    bool verify_peer(
        std::string_view peerId,
        std::span<const std::uint8_t> nonce,
        std::span<const std::uint8_t> proof
    ) override;
    std::optional<std::array<std::uint8_t, SC_AUTH_PROOF_BYTES>> create_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> peerNonce
    ) override;
    std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override;
    bool write_credential(std::string_view peerId) override;
    void reset() noexcept override;

private:
    bool active_for(std::string_view peerId) const noexcept;

    std::string windowsPeerId_;
    WindowsPeerSecretStore store_;
    ApprovalCallback approve_;
    std::string activePeerId_;
    std::vector<std::uint8_t> activeSecret_;
    std::array<std::uint8_t, 32> responderChallenge_{};
    std::array<std::uint8_t, 32> initiatorChallenge_{};
    bool responderChallengeReady_ = false;
    bool initiatorChallengeReady_ = false;
    bool candidateCredential_ = false;
    bool rustAuthReady_ = false;
};

}  // namespace superconnect

#endif
