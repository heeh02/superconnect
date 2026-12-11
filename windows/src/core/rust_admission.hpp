#pragma once

#include "superconnect_admission.h"

#include <array>
#include <cstddef>
#include <cstdint>

extern "C" std::uint32_t sc_windows_admission_active_marker_v1(void);

namespace superconnect {

inline constexpr std::size_t kRustAdmissionMaxEffects = 4;

struct RustAdmissionEffects {
    std::array<ScAdmissionEffectV1, kRustAdmissionMaxEffects> values{};
    std::size_t count = 0;
};

/// Single-owner, serial adapter over the portable Rust admission reducer.
/// It retains no driver pointer and executes no effect itself.
class RustAdmission final {
public:
    explicit RustAdmission(std::uint32_t maxPending);
    ~RustAdmission();

    RustAdmission(const RustAdmission&) = delete;
    RustAdmission& operator=(const RustAdmission&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus apply(
        std::uint32_t kind,
        std::uint64_t owner,
        std::uint64_t token,
        RustAdmissionEffects& output
    ) noexcept;
    [[nodiscard]] ScStatus snapshot(ScAdmissionSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    ScAdmissionV1* handle_ = nullptr;
};

}  // namespace superconnect
