#pragma once

#ifdef _WIN32
#include "win/windows_discovery_catalog.hpp"
#include "win/windows_discovery_network.hpp"

#include <memory>

namespace superconnect {

// One short-lived, user-initiated lookup. WinDNS callbacks are independent of
// HWND lifetime. Only the UI thread starts, polls, selects, or cancels a search.
class WindowsDiscoveryBrowser final {
public:
    explicit WindowsDiscoveryBrowser(WindowsDiscoveryApi api = {}) noexcept;
    ~WindowsDiscoveryBrowser();
    WindowsDiscoveryBrowser(const WindowsDiscoveryBrowser&) = delete;
    WindowsDiscoveryBrowser& operator=(const WindowsDiscoveryBrowser&) = delete;

    [[nodiscard]] bool start();
    [[nodiscard]] bool active() const noexcept { return state_ != nullptr; }
    [[nodiscard]] std::vector<WindowsDiscoveryChoice> poll();
    [[nodiscard]] std::optional<std::wstring> take(const WindowsDiscoveryChoice& choice);
    void cancel() noexcept;

private:
    struct State;
    WindowsDiscoveryApi api_;
    std::uint64_t generation_ = 0;
    std::shared_ptr<State> state_;
};

} // namespace superconnect
#endif
