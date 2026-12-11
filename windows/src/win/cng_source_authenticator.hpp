#pragma once

#ifdef _WIN32

#include "core/source_session.hpp"
#include "win/windows_peer_secret_store.hpp"

#include <array>
#include <filesystem>
#include <string>
#include <vector>

namespace superconnect {

/// Source-side SC-AUTH-v1 owner. Pair secrets and enrollment private keys never leave this class.
class CngSourceAuthenticator final : public SourceAuthenticator {
public:
    explicit CngSourceAuthenticator(
        std::string windowsPeerId,
        std::filesystem::path credentialDirectory = {}
    );
    ~CngSourceAuthenticator() override;

    [[nodiscard]] std::optional<std::array<std::uint8_t, 65>>
    local_enrollment_public_key() override;
    CredentialState load_credential(std::string_view peerId) override;
    bool open_enrollment(
        std::string_view peerId,
        std::span<const std::uint8_t> peerPublicKey,
        std::span<const std::uint8_t> sealedSecret,
        std::span<const std::uint8_t> salt,
        std::span<const std::uint8_t> aeadNonce
    ) override;
    [[nodiscard]] std::optional<AuthProof> create_auth_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> responderChallenge
    ) override;
    [[nodiscard]] bool verify_mutual_proof(
        std::string_view peerId,
        std::span<const std::uint8_t> localChallenge,
        std::span<const std::uint8_t> proof
    ) override;
    [[nodiscard]] std::optional<RustSecureRecordMaterial> record_material(
        std::string_view peerId
    ) override;
    bool write_credential(std::string_view peerId) override;
    void reset() noexcept override;

private:
    bool ensure_enrollment_key() noexcept;
    bool active_for(std::string_view peerId) const noexcept;
    void clear_active() noexcept;

    std::string windowsPeerId_;
    WindowsPeerSecretStore store_;
    std::vector<std::uint8_t> activeSecret_;
    std::string activePeerId_;
    std::array<std::uint8_t, 32> localPrivateKey_{};
    std::array<std::uint8_t, 65> localPublicKey_{};
    std::array<std::uint8_t, 32> responderChallenge_{};
    std::array<std::uint8_t, 32> initiatorChallenge_{};
    bool localKeyReady_ = false;
    bool responderChallengeReady_ = false;
    bool initiatorChallengeReady_ = false;
    bool candidateCredential_ = false;
    bool rustAuthReady_ = false;
};

}  // namespace superconnect

#endif
