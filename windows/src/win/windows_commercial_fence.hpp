#pragma once

#include "win/windows_commercial_access.hpp"

#include <cstdint>
#include <mutex>
#include <optional>

namespace superconnect {

/// Process-local owner for commercial activation/grant operation fences. Each issued pair is
/// strictly monotonic and is never reconstructed from a product, registry or UI constant.
class WindowsCommercialFenceOwner final {
public:
    [[nodiscard]] std::optional<WindowsListenerFence> issue() noexcept;
    [[nodiscard]] std::optional<WindowsListenerFence> latest() const noexcept;

private:
    mutable std::mutex mutex_;
    std::uint64_t nextOperation_ = 1;
    std::uint64_t nextGeneration_ = 1;
    std::optional<WindowsListenerFence> latest_;
};

WindowsCommercialFenceOwner& windows_commercial_fence_owner();

}  // namespace superconnect
