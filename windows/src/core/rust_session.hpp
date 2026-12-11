#pragma once

#include "superconnect_session.h"

#include <array>
#include <cstddef>
#include <cstdint>
#include <span>

extern "C" std::uint32_t sc_windows_session_active_marker_v1(void);

namespace superconnect {

struct RustSessionEvent {
    std::uint32_t type = 0;
    std::uint32_t credential_state = SC_SESSION_CREDENTIAL_NONE;
    std::uint64_t generation = 0;
    std::uint64_t operation = 0;
    std::uint64_t first = 0;
    std::uint64_t second = 0;
    std::uint64_t third = 0;
    std::uint16_t auth_version = 0;
    bool flag = false;
    std::span<const std::uint8_t> identity{};
};

struct RustSessionEffectBatch {
    std::array<ScSessionEffectV1, SC_SESSION_MAX_EFFECTS_V1> values{};
    std::size_t count = 0;
};

[[nodiscard]] bool decode_rust_session_event(
    const RustSessionEvent& input,
    ScSessionEventV1& output
) noexcept;

/// Single-owner, serial adapter over ScSession. It copies every event/effect and
/// retains no platform pointer, socket, credential, JSON or crypto object.
class RustSession final {
public:
    RustSession(
        std::uint64_t generation,
        std::uint64_t firstOperation,
        std::uint64_t localEnrollmentKey,
        std::uint32_t origin,
        std::span<const std::uint8_t> localIdentity
    );
    ~RustSession();

    RustSession(const RustSession&) = delete;
    RustSession& operator=(const RustSession&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] std::uint64_t generation() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustSessionEvent& event,
        RustSessionEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScSessionSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScSessionV1* handle_ = nullptr;
    std::uint64_t generation_ = 0;
};

}  // namespace superconnect
