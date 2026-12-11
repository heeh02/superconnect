#include "win/windows_input_capture.hpp"

#ifdef _WIN32

#include <hidusage.h>
#include <utility>
#include <vector>

namespace superconnect {

WindowsInputCapture* WindowsInputCapture::active_ = nullptr;

WindowsInputCapture::WindowsInputCapture(
    InputOwnershipDriver& ownership,
    InputCallback onInput,
    EscapeReleasedCallback onEscapeReleased
) : ownership_(ownership),
    onInput_(std::move(onInput)),
    onEscapeReleased_(std::move(onEscapeReleased)) {}

WindowsInputCapture::~WindowsInputCapture() {
    uninstall();
}

bool WindowsInputCapture::install(HWND window) {
    if (active_ != nullptr || window == nullptr) {
        return false;
    }
    window_ = window;

    RAWINPUTDEVICE devices[2]{};
    devices[0].usUsagePage = HID_USAGE_PAGE_GENERIC;
    devices[0].usUsage = HID_USAGE_GENERIC_MOUSE;
    devices[0].dwFlags = RIDEV_INPUTSINK;
    devices[0].hwndTarget = window;
    devices[1].usUsagePage = HID_USAGE_PAGE_GENERIC;
    devices[1].usUsage = HID_USAGE_GENERIC_KEYBOARD;
    devices[1].dwFlags = RIDEV_INPUTSINK;
    devices[1].hwndTarget = window;
    if (!RegisterRawInputDevices(devices, 2, sizeof(RAWINPUTDEVICE))) {
        window_ = nullptr;
        return false;
    }

    active_ = this;
    keyboardHook_ = SetWindowsHookExW(WH_KEYBOARD_LL, keyboard_hook, GetModuleHandleW(nullptr), 0);
    mouseHook_ = SetWindowsHookExW(WH_MOUSE_LL, mouse_hook, GetModuleHandleW(nullptr), 0);
    if (keyboardHook_ == nullptr || mouseHook_ == nullptr) {
        uninstall();
        return false;
    }
    return true;
}

void WindowsInputCapture::uninstall() {
    if (keyboardHook_ != nullptr) {
        UnhookWindowsHookEx(keyboardHook_);
        keyboardHook_ = nullptr;
    }
    if (mouseHook_ != nullptr) {
        UnhookWindowsHookEx(mouseHook_);
        mouseHook_ = nullptr;
    }
    if (active_ == this) {
        active_ = nullptr;
    }
    window_ = nullptr;
    modifierFlags_ = 0;
    mouseButtons_ = 0;
    rightAltHeld_ = false;
}

void WindowsInputCapture::handle_raw_input(LPARAM lParam) {
    UINT size = 0;
    if (GetRawInputData(reinterpret_cast<HRAWINPUT>(lParam), RID_INPUT, nullptr, &size,
                        sizeof(RAWINPUTHEADER)) != 0 || size == 0) {
        return;
    }
    std::vector<std::uint8_t> storage(size);
    if (GetRawInputData(reinterpret_cast<HRAWINPUT>(lParam), RID_INPUT, storage.data(), &size,
                        sizeof(RAWINPUTHEADER)) != size) {
        return;
    }
    const auto* input = reinterpret_cast<const RAWINPUT*>(storage.data());
    if (input->header.dwType != RIM_TYPEMOUSE) {
        return;  // Keyboard edges are forwarded by the hook so suppression and forwarding stay atomic.
    }
    if (ownership_.route_input(InputOwnershipKind::pointer)) {
        emit_pointer(mouseButtons_ == 0 ? InputType::hover : InputType::touchMove,
                     input->data.mouse.lLastX, input->data.mouse.lLastY);
    }
}

void WindowsInputCapture::release_for_focus_loss() {
    ownership_.release_requested("focus_lost");
}

LRESULT CALLBACK WindowsInputCapture::keyboard_hook(int code, WPARAM wParam, LPARAM lParam) {
    if (code < 0 || active_ == nullptr) {
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }
    const auto* event = reinterpret_cast<const KBDLLHOOKSTRUCT*>(lParam);
    if ((event->flags & (LLKHF_INJECTED | LLKHF_LOWER_IL_INJECTED)) != 0) {
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }
    const bool down = wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN;
    if ((event->vkCode == VK_LWIN || event->vkCode == VK_RWIN) && down
        && active_->ownership_.state() == InputOwnershipState::remote) {
        // Keep the Windows security/shell namespace local. Releasing capture on Win-down
        // means Win+L and other shell chords receive their complete remaining sequence,
        // while the reliable reset prevents any remote modifier/button from sticking.
        active_->ownership_.release_requested("windows_system_key");
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }

    const auto ownershipState = active_->ownership_.state();
    if (event->vkCode == VK_RMENU
        && (ownershipState != InputOwnershipState::local || active_->rightAltHeld_)) {
        // Right Alt is a local escape gesture, including the Ctrl+RightAlt sequence
        // emitted for AltGr. Neither edge can reach the peer. input_reset clears a
        // Ctrl/Alt edge that may already have crossed before Right Alt was observed.
        if (down && !active_->rightAltHeld_) {
            active_->rightAltHeld_ = true;
            active_->ownership_.escape("right_alt");
        } else if (!down && active_->rightAltHeld_) {
            active_->rightAltHeld_ = false;
            if (active_->onEscapeReleased_) active_->onEscapeReleased_();
        }
        return 1;
    }

    const bool forward = active_->ownership_.route_input(InputOwnershipKind::key);
    if (forward && active_->onInput_) {
        const std::uint8_t modifier = modifier_bit(event->vkCode);
        if (modifier != 0) {
            if (down) active_->modifierFlags_ |= modifier;
            else active_->modifierFlags_ &= static_cast<std::uint8_t>(~modifier);
        }
        InputEvent input;
        input.type = down ? InputType::keyDown : InputType::keyUp;
        input.tool = InputTool::mouse;
        input.flags = active_->modifierFlags_;
        input.timestampMs = GetTickCount64();
        input.keyCode = legacy_key_code(event->vkCode);
        active_->onInput_(input);
    }
    return forward ? 1 : CallNextHookEx(nullptr, code, wParam, lParam);
}

LRESULT CALLBACK WindowsInputCapture::mouse_hook(int code, WPARAM wParam, LPARAM lParam) {
    if (code < 0 || active_ == nullptr) {
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }
    const auto* event = reinterpret_cast<const MSLLHOOKSTRUCT*>(lParam);
    if ((event->flags & (LLMHF_INJECTED | LLMHF_LOWER_IL_INJECTED)) != 0) {
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }
    if (wParam == WM_MOUSEMOVE) {
        // Relative motion is admitted once through WM_INPUT. Suppress the duplicate
        // low-level event only while Rust says the remote owns input.
        return active_->ownership_.state() == InputOwnershipState::remote
            ? 1 : CallNextHookEx(nullptr, code, wParam, lParam);
    }
    const bool supportedEdge = wParam == WM_LBUTTONDOWN || wParam == WM_LBUTTONUP
        || wParam == WM_RBUTTONDOWN || wParam == WM_RBUTTONUP
        || wParam == WM_MOUSEWHEEL || wParam == WM_MOUSEHWHEEL;
    if (!supportedEdge) {
        return active_->ownership_.state() == InputOwnershipState::remote
            ? 1 : CallNextHookEx(nullptr, code, wParam, lParam);
    }
    const bool forward = active_->ownership_.route_input(InputOwnershipKind::pointer);
    if (!forward) return CallNextHookEx(nullptr, code, wParam, lParam);

    switch (wParam) {
    case WM_LBUTTONDOWN:
        active_->mouseButtons_ |= 0x01;
        active_->emit_pointer(InputType::touchDown);
        break;
    case WM_LBUTTONUP:
        active_->mouseButtons_ &= static_cast<std::uint8_t>(~0x01);
        active_->emit_pointer(InputType::touchUp);
        break;
    case WM_RBUTTONDOWN:
        active_->mouseButtons_ |= 0x02;
        active_->emit_pointer(InputType::touchDown);
        break;
    case WM_RBUTTONUP:
        active_->mouseButtons_ &= static_cast<std::uint8_t>(~0x02);
        active_->emit_pointer(InputType::touchUp);
        break;
    case WM_MOUSEWHEEL: {
        const auto delta = static_cast<short>(HIWORD(event->mouseData));
        active_->emit_pointer(InputType::scroll, 0, 0, 0, static_cast<float>(delta) / WHEEL_DELTA);
        break;
    }
    case WM_MOUSEHWHEEL: {
        const auto delta = static_cast<short>(HIWORD(event->mouseData));
        active_->emit_pointer(InputType::scroll, 0, 0, static_cast<float>(delta) / WHEEL_DELTA, 0);
        break;
    }
    default:
        return CallNextHookEx(nullptr, code, wParam, lParam);
    }
    return 1;
}

std::uint8_t WindowsInputCapture::modifier_bit(DWORD virtualKey) {
    // Wire flags describe the Mac injector's behavior rather than Windows virtual-key names.
    // Preserve muscle memory: Windows Ctrl shortcuts become Mac Command shortcuts and Alt becomes
    // Option. The Windows key is reserved locally by keyboard_hook so shell/security chords survive.
    switch (virtualKey) {
    case VK_SHIFT: case VK_LSHIFT: case VK_RSHIFT: return 0x01;
    case VK_CONTROL: case VK_LCONTROL: case VK_RCONTROL: return 0x04;
    case VK_MENU: case VK_LMENU: case VK_RMENU: return 0x08;
    case VK_LWIN: case VK_RWIN: return 0;
    default: return 0;
    }
}

std::uint16_t WindowsInputCapture::legacy_key_code(DWORD virtualKey) {
    if (virtualKey >= 'A' && virtualKey <= 'Z') {
        return static_cast<std::uint16_t>(2017 + virtualKey - 'A');
    }
    if (virtualKey >= '0' && virtualKey <= '9') {
        return static_cast<std::uint16_t>(2000 + virtualKey - '0');
    }
    if (virtualKey >= VK_F1 && virtualKey <= VK_F12) {
        return static_cast<std::uint16_t>(2090 + virtualKey - VK_F1);
    }
    switch (virtualKey) {
    case VK_UP: return 2012;
    case VK_DOWN: return 2013;
    case VK_LEFT: return 2014;
    case VK_RIGHT: return 2015;
    case VK_SPACE: return 2050;
    case VK_RETURN: return 2054;
    case VK_TAB: return 2049;
    case VK_BACK: return 2055;
    case VK_DELETE: return 2071;
    case VK_ESCAPE: return 2070;
    case VK_HOME: return 2081;
    case VK_END: return 2082;
    case VK_PRIOR: return 2068;
    case VK_NEXT: return 2069;
    case VK_INSERT: return 2083;
    case VK_OEM_COMMA: return 2043;
    case VK_OEM_PERIOD: return 2044;
    case VK_OEM_3: return 2056;
    case VK_OEM_MINUS: return 2057;
    case VK_OEM_PLUS: return 2058;
    case VK_OEM_4: return 2059;
    case VK_OEM_6: return 2060;
    case VK_OEM_5: return 2061;
    case VK_OEM_1: return 2062;
    case VK_OEM_7: return 2063;
    case VK_OEM_2: return 2064;
    case VK_CAPITAL: return 2074;
    default: return 0;
    }
}

void WindowsInputCapture::emit_pointer(
    InputType type,
    long dx,
    long dy,
    float scrollX,
    float scrollY
) {
    if (!onInput_) return;
    InputEvent input;
    input.type = type;
    input.tool = InputTool::mouse;
    input.buttons = mouseButtons_;
    input.timestampMs = GetTickCount64();
    input.x = static_cast<float>(dx);
    input.y = static_cast<float>(dy);
    input.scrollX = scrollX;
    input.scrollY = scrollY;
    onInput_(input);
}

}  // namespace superconnect

#endif
