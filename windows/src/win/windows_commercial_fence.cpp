#include "win/windows_commercial_fence.hpp"

#include <limits>

namespace superconnect {

std::optional<WindowsListenerFence> WindowsCommercialFenceOwner::issue() noexcept {
    std::scoped_lock lock(mutex_);
    if (nextOperation_ == std::numeric_limits<std::uint64_t>::max()
        || nextGeneration_ == std::numeric_limits<std::uint64_t>::max()) {
        return std::nullopt;
    }
    latest_ = WindowsListenerFence{nextOperation_++, nextGeneration_++};
    return latest_;
}

std::optional<WindowsListenerFence> WindowsCommercialFenceOwner::latest() const noexcept {
    std::scoped_lock lock(mutex_);
    return latest_;
}

WindowsCommercialFenceOwner& windows_commercial_fence_owner() {
    static WindowsCommercialFenceOwner owner;
    return owner;
}

}  // namespace superconnect
