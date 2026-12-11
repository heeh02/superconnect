#pragma once

#ifdef _WIN32

#include "core/input_codec.hpp"
#include "input/input_ownership_driver.hpp"

#include <functional>
#include <windows.h>

namespace superconnect {

/// Win32 adapter around the portable capture controller. Callbacks must enqueue and return quickly;
/// low-level hook callbacks must never perform socket I/O.
class WindowsInputCapture {
public:
    using InputCallback = std::function<void(const InputEvent&)>;
    using EscapeReleasedCallback = std::function<void()>;

    WindowsInputCapture(
        InputOwnershipDriver& ownership,
        InputCallback onInput,
        EscapeReleasedCallback onEscapeReleased
    );
    ~WindowsInputCapture();

    WindowsInputCapture(const WindowsInputCapture&) = delete;
    WindowsInputCapture& operator=(const WindowsInputCapture&) = delete;

    bool install(HWND window);
    void uninstall();
    void handle_raw_input(LPARAM lParam);
    void release_for_focus_loss();
    bool right_alt_held() const noexcept { return rightAltHeld_; }

private:
    static LRESULT CALLBACK keyboard_hook(int code, WPARAM wParam, LPARAM lParam);
    static LRESULT CALLBACK mouse_hook(int code, WPARAM wParam, LPARAM lParam);
    static std::uint16_t legacy_key_code(DWORD virtualKey);
    static std::uint8_t modifier_bit(DWORD virtualKey);
    void emit_pointer(InputType type, long dx = 0, long dy = 0,
                      float scrollX = 0, float scrollY = 0);

    InputOwnershipDriver& ownership_;
    InputCallback onInput_;
    EscapeReleasedCallback onEscapeReleased_;
    HWND window_ = nullptr;
    HHOOK keyboardHook_ = nullptr;
    HHOOK mouseHook_ = nullptr;
    std::uint8_t modifierFlags_ = 0;
    std::uint8_t mouseButtons_ = 0;
    bool rightAltHeld_ = false;

    static WindowsInputCapture* active_;
};

}  // namespace superconnect

#endif
