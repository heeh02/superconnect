#pragma once
#ifdef _WIN32
#include "win/windows_receiver_server.hpp"
#include "win/windows_phone_control_binding.hpp"
#include "win/windows_input_ownership_host.hpp"
#include "win/windows_receiver_runtime.hpp"

namespace superconnect {

struct WindowsPhoneControlFacts {
    WindowsPeerControlSnapshot peer;
    std::uint64_t geometryRevision = 0;
    int width = 0;
    int height = 0;
    bool inputSupported = false;
    bool focused = false;
    bool windowed = false;
};

WindowsPhoneControlFacts windows_phone_control_facts(
    HWND window, WindowsReceiverRuntimeContext runtime, bool windowed);

// One UI-thread gesture owner. Coordinates are normalized phone events, never raw mouse deltas.
class WindowsPhoneControl final {
public:
    static constexpr UINT menuCommand = 0xA910;
    void install_menu(HWND window);
    bool handle_message(HWND window, UINT message, WPARAM wParam, LPARAM lParam,
        const WindowsPhoneControlFacts& facts, WindowsInputOwnershipHost* host);
    [[nodiscard]] bool opted_in() const noexcept { return optedIn_; }
private:
    void cancel(HWND window, WindowsInputOwnershipHost* host, const char* reason);
    bool optedIn_ = false;
    bool fingerDown_ = false;
    std::uint64_t generation_ = 0;
    std::uint64_t geometryRevision_ = 0;
};

}  // namespace superconnect
#endif
