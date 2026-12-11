#pragma once

#include "superconnect_input_ownership.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(_WIN32)
#define SC_WINDOWS_INPUT_EXPORT __declspec(dllexport)
#else
#define SC_WINDOWS_INPUT_EXPORT
#endif

extern "C" SC_WINDOWS_INPUT_EXPORT std::uint32_t
sc_windows_input_ownership_active_marker_v1(void);

namespace superconnect {

struct RustInputOwnershipEvent {
    std::uint32_t type = 0;
    std::uint32_t value = 0;
    std::uint64_t generation = 0;
    std::uint64_t sequence = 0;
    std::uint64_t driverOperationId = 0;
    std::uint64_t remoteResetId = 0;
};

struct RustInputOwnershipEffectBatch {
    std::array<ScInputOwnershipEffectV1, SC_INPUT_OWNERSHIP_MAX_EFFECTS> values{};
    std::size_t count = 0;
};

/// Single-owner typed adapter over ScInputOwnership. Native code keeps hooks,
/// sockets and UI callbacks; only semantic events and effects cross this seam.
class RustInputOwnership final {
public:
    explicit RustInputOwnership(std::uint64_t firstActionId = 1) noexcept;
    ~RustInputOwnership();

    RustInputOwnership(const RustInputOwnership&) = delete;
    RustInputOwnership& operator=(const RustInputOwnership&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        const RustInputOwnershipEvent& event,
        RustInputOwnershipEffectBatch& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScInputOwnershipSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScInputOwnershipV1* handle_ = nullptr;
};

}  // namespace superconnect
