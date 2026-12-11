#pragma once

#include "superconnect_source_lifecycle.h"

#include <array>
#include <cstddef>
#include <cstdint>

namespace superconnect {

struct RustSourceLifecycleEffect {
    std::uint32_t type = 0;
    std::uint32_t rejection = SC_SOURCE_LIFECYCLE_REJECTION_NONE;
    std::uint64_t generation = 0;
};

/// Single-owner adapter over the canonical source generation reducer. It owns no driver.
class RustSourceLifecycle final {
public:
    explicit RustSourceLifecycle(std::uint64_t firstGeneration = 1) noexcept;
    ~RustSourceLifecycle();

    RustSourceLifecycle(const RustSourceLifecycle&) = delete;
    RustSourceLifecycle& operator=(const RustSourceLifecycle&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] ScStatus start(RustSourceLifecycleEffect& output) noexcept;
    [[nodiscard]] ScStatus stop(RustSourceLifecycleEffect& output) noexcept;
    [[nodiscard]] ScStatus stop_drained(
        std::uint64_t generation, RustSourceLifecycleEffect& output
    ) noexcept;
    [[nodiscard]] bool accepts_callback(std::uint64_t generation) const noexcept;
    [[nodiscard]] ScStatus snapshot(ScSourceLifecycleSnapshotV1& output) const noexcept;
    void close() noexcept;

private:
    [[nodiscard]] ScStatus apply(
        std::uint32_t type, std::uint64_t generation, RustSourceLifecycleEffect& output
    ) noexcept;

    ScSourceLifecycleV1* handle_ = nullptr;
};

}  // namespace superconnect
