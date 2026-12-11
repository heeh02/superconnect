#include "core/receiver_session.hpp"

#include <limits>
#include <utility>

namespace superconnect {

std::uint64_t ReceiverSession::add_text_artifact(std::string value) {
    if (artifacts_.size() >= kMaxArtifacts || nextArtifact_ == 0) {
        fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
        return 0;
    }
    const auto id = nextArtifact_;
    nextArtifact_ = id == std::numeric_limits<std::uint64_t>::max() ? 0 : id + 1;
    artifacts_.emplace(id, Artifact{.kind = ArtifactKind::text, .text = std::move(value)});
    return id;
}

std::uint64_t ReceiverSession::add_bytes_artifact(std::vector<std::uint8_t> value) {
    if (artifacts_.size() >= kMaxArtifacts || nextArtifact_ == 0) {
        fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
        return 0;
    }
    const auto id = nextArtifact_;
    nextArtifact_ = id == std::numeric_limits<std::uint64_t>::max() ? 0 : id + 1;
    artifacts_.emplace(id, Artifact{.kind = ArtifactKind::bytes, .bytes = std::move(value)});
    return id;
}

std::uint64_t ReceiverSession::add_challenge_artifact(AuthChallenge value) {
    if (artifacts_.size() >= kMaxArtifacts || nextArtifact_ == 0) {
        fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
        return 0;
    }
    const auto id = nextArtifact_;
    nextArtifact_ = id == std::numeric_limits<std::uint64_t>::max() ? 0 : id + 1;
    artifacts_.emplace(id, Artifact{
        .kind = ArtifactKind::challenge,
        .challenge = std::move(value),
    });
    return id;
}

std::uint64_t ReceiverSession::add_opaque_artifact() {
    if (artifacts_.size() >= kMaxArtifacts || nextArtifact_ == 0) {
        fail_transport("auth_failed", SC_CONTROL_ERROR_REASON_AUTH_FAILED_V1);
        return 0;
    }
    const auto id = nextArtifact_;
    nextArtifact_ = id == std::numeric_limits<std::uint64_t>::max() ? 0 : id + 1;
    artifacts_.emplace(id, Artifact{});
    return id;
}

const std::string* ReceiverSession::text_artifact(std::uint64_t id) const {
    const auto found = artifacts_.find(id);
    return found != artifacts_.end() && found->second.kind == ArtifactKind::text
        ? &found->second.text : nullptr;
}

const std::vector<std::uint8_t>* ReceiverSession::bytes_artifact(std::uint64_t id) const {
    const auto found = artifacts_.find(id);
    return found != artifacts_.end() && found->second.kind == ArtifactKind::bytes
        ? &found->second.bytes : nullptr;
}

const AuthChallenge* ReceiverSession::challenge_artifact(std::uint64_t id) const {
    const auto found = artifacts_.find(id);
    return found != artifacts_.end() && found->second.kind == ArtifactKind::challenge
        ? &found->second.challenge : nullptr;
}

void ReceiverSession::remove_artifact(std::uint64_t id) noexcept {
    const auto found = artifacts_.find(id);
    if (found == artifacts_.end()) return;
    auto& value = found->second;
    std::fill(value.text.begin(), value.text.end(), '\0');
    std::fill(value.bytes.begin(), value.bytes.end(), 0);
    value.challenge.ephemeralPublicKey.fill(0);
    value.challenge.nonce.fill(0);
    value.challenge.encryptedSecret.fill(0);
    value.challenge.salt.fill(0);
    value.challenge.aeadNonce.fill(0);
    artifacts_.erase(found);
}

void ReceiverSession::clear_artifacts() noexcept {
    while (!artifacts_.empty()) remove_artifact(artifacts_.begin()->first);
}

}  // namespace superconnect
