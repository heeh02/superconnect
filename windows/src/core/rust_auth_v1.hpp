#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <span>
#include <string_view>

namespace superconnect {

enum class RustAuthV1Status : std::uint8_t {
    success,
    invalidArgument,
    authenticationFailed,
    internalError,
};

template<std::size_t Size>
struct RustAuthV1BytesResult {
    RustAuthV1Status status = RustAuthV1Status::internalError;
    std::array<std::uint8_t, Size> bytes{};

    explicit operator bool() const noexcept {
        return status == RustAuthV1Status::success;
    }
};

/// Fixed-width, deterministic SC-AUTH-v1 adapter. It retains no pointer or secret and owns no
/// Windows resource; entropy, credential storage, UI and handshake timing remain platform concerns.
class RustAuthV1 final {
public:
    static bool runtime_available() noexcept;
    static bool validate_peer_id(std::string_view peerId) noexcept;

    static RustAuthV1BytesResult<32> create_proof(
        std::span<const std::uint8_t> pairSecret,
        std::string_view proverId,
        std::string_view verifierId,
        std::span<const std::uint8_t> nonce
    ) noexcept;
    static RustAuthV1Status verify_proof(
        std::span<const std::uint8_t> proof,
        std::span<const std::uint8_t> pairSecret,
        std::string_view proverId,
        std::string_view verifierId,
        std::span<const std::uint8_t> nonce
    ) noexcept;
    static RustAuthV1BytesResult<65> public_key(
        std::span<const std::uint8_t> privateScalar
    ) noexcept;
    static RustAuthV1BytesResult<32> derive_pair_key(
        std::span<const std::uint8_t> privateScalar,
        std::span<const std::uint8_t> peerPublicKey,
        std::span<const std::uint8_t> pairingSalt
    ) noexcept;
    static RustAuthV1BytesResult<48> seal_pair_secret(
        std::span<const std::uint8_t> pairSecret,
        std::span<const std::uint8_t> pairKey,
        std::span<const std::uint8_t> nonce
    ) noexcept;
    static RustAuthV1BytesResult<32> open_pair_secret(
        std::span<const std::uint8_t> sealedSecret,
        std::span<const std::uint8_t> pairKey,
        std::span<const std::uint8_t> nonce
    ) noexcept;
};

}  // namespace superconnect
