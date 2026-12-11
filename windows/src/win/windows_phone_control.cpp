#include "win/windows_phone_control.hpp"
#ifdef _WIN32
#include "presentation/receiver_content_geometry.hpp"
#include "win/windows_gui_projection.hpp"
#include "win/windows_product_admission.hpp"
#include "../../../ui/generated/windows/receiver_display_mode_contract.generated.hpp"
#include <algorithm>
#include <windowsx.h>

namespace superconnect {

WindowsPhoneControlFacts windows_phone_control_facts(
    HWND window, WindowsReceiverRuntimeContext runtime, bool windowed) {
    WindowsPhoneControlFacts result;
    result.authorized = windows_receiver_product_authorized();
    result.focused = GetForegroundWindow() == window && GetFocus() == window;
    result.windowed = windowed;
    if (!runtime.server || !runtime.presentation || !runtime.video) return result;
    result.peer = runtime.server->control_snapshot();
    const auto snapshot = runtime.presentation->snapshot();
    result.width = snapshot.videoWidth;
    result.height = snapshot.videoHeight;
    if (snapshot.generation == result.peer.generation) {
        result.geometryRevision = runtime.video->input_geometry_revision(
            snapshot.generation, result.width, result.height);
    }
    return result;
}

void WindowsPhoneControl::install_menu(HWND window) {
    const auto menu = GetSystemMenu(window, FALSE);
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING | MF_GRAYED, menuCommand, L"Control phone (F8)");
}

void WindowsPhoneControl::cancel(HWND window, WindowsInputOwnershipHost* host, const char* reason) {
    optedIn_ = false;
    fingerDown_ = false;
    generation_ = geometryRevision_ = 0;
    if (host && host->phone_mode()) host->release(reason);
    if (GetCapture() == window) ReleaseCapture();
    CheckMenuItem(GetSystemMenu(window, FALSE), menuCommand, MF_BYCOMMAND | MF_UNCHECKED);
}

bool WindowsPhoneControl::handle_message(HWND window, UINT message, WPARAM wParam, LPARAM lParam,
    const WindowsPhoneControlFacts& facts, WindowsInputOwnershipHost* host) {
    if (host) host->settle_phone_reset();
    if (message == WindowsInputOwnershipHost::phoneResetMessage) {
        return true;
    }
    const bool sourceAttestation = facts.peer.binding && windows_phone_control_binding(*facts.peer.binding);
    const bool geometry = facts.geometryRevision != 0 && facts.width > 0 && facts.height > 0;
    const bool sessionReady = facts.authorized && facts.windowed && facts.peer.ready;
    const bool eligible = receiver_display::desktopInteractiveMirrorEnabled
        && sessionReady && facts.peer.recordActive && sourceAttestation && geometry && facts.focused;
    if (optedIn_ && (receiver_display::requiresInteractiveMirrorRelease(optedIn_, sessionReady,
        facts.peer.recordActive, sourceAttestation, sourceAttestation, sourceAttestation,
        geometry, facts.focused, facts.peer.generation == 0, !facts.authorized)
        || generation_ != facts.peer.generation || geometryRevision_ != facts.geometryRevision)) {
        cancel(window, host, "phone_control_facts_changed");
    }
    EnableMenuItem(GetSystemMenu(window, FALSE), menuCommand,
        MF_BYCOMMAND | (eligible ? MF_ENABLED : MF_GRAYED));
    if ((message == WM_KEYDOWN && wParam == VK_F8)
        || (message == WM_SYSCOMMAND && (wParam & 0xFFF0) == menuCommand)) {
        if (optedIn_) cancel(window, host, "phone_control_opt_out");
        else if (eligible && host && host->state() == InputOwnershipState::local) {
            optedIn_ = true;
            generation_ = facts.peer.generation;
            geometryRevision_ = facts.geometryRevision;
            CheckMenuItem(GetSystemMenu(window, FALSE), menuCommand, MF_BYCOMMAND | MF_CHECKED);
        }
        return true;
    }
    if (!optedIn_) return false;
    if (message == WM_KILLFOCUS || message == WM_SIZE || message == WM_DPICHANGED || message == WM_CLOSE
        || (message == WM_CAPTURECHANGED && fingerDown_ && reinterpret_cast<HWND>(lParam) != window)
        || ((message == WM_KEYDOWN || message == WM_SYSKEYDOWN)
            && (wParam == VK_ESCAPE || wParam == VK_RMENU
                || (wParam == VK_MENU && (lParam & (1LL << 24)) != 0)))) {
        cancel(window, host, "phone_control_released");
        return false;
    }
    if (message != WM_LBUTTONDOWN && message != WM_LBUTTONUP && message != WM_MOUSEMOVE
        && message != WM_MOUSEWHEEL && message != WM_MOUSEHWHEEL) return false;
    POINT point{GET_X_LPARAM(lParam), GET_Y_LPARAM(lParam)};
    if (message == WM_MOUSEWHEEL || message == WM_MOUSEHWHEEL) ScreenToClient(window, &point);
    RECT client{};
    GetClientRect(window, &client);
    const auto content = receiver_content_rect(facts.width, facts.height, client.right, client.bottom);
    if (fingerDown_ && (message == WM_MOUSEMOVE || message == WM_LBUTTONUP)
        && content.width > 0 && content.height > 0) {
        point.x = std::clamp<LONG>(point.x, content.x, content.x + content.width - 1);
        point.y = std::clamp<LONG>(point.y, content.y, content.y + content.height - 1);
    }
    const bool hit = content.contains(point.x, point.y);
    if (!receiver_display::canCaptureDesktopInteractiveMirror(optedIn_, sessionReady,
        facts.peer.recordActive, sourceAttestation, sourceAttestation, sourceAttestation,
        geometry, facts.focused, hit)) {
        if (fingerDown_) cancel(window, host, "pointer_left_phone");
        return true;
    }
    if ((message == WM_MOUSEMOVE || message == WM_LBUTTONUP) && !fingerDown_) return true;
    if (!host || !host->begin_phone(generation_)) { cancel(window, host, "phone_driver_unavailable"); return true; }
    InputEvent event;
    event.tool = InputTool::mouse;
    event.pointerId = 1;
    event.timestampMs = GetTickCount64();
    event.x = static_cast<float>(point.x - content.x) / std::max(1, content.width - 1);
    event.y = static_cast<float>(point.y - content.y) / std::max(1, content.height - 1);
    if (message == WM_LBUTTONDOWN) { event.type = InputType::touchDown; fingerDown_ = true; SetCapture(window); }
    else if (message == WM_LBUTTONUP) event.type = InputType::touchUp;
    else if (message == WM_MOUSEMOVE) event.type = InputType::touchMove;
    else {
        event.type = InputType::scroll;
        // The phone consumer adds screen-pixel offsets: one detent maps to 120 pixels,
        // with high-resolution wheel deltas scaling proportionally. Legacy notch input is separate.
        const float delta = static_cast<float>(GET_WHEEL_DELTA_WPARAM(wParam));
        if (message == WM_MOUSEWHEEL) event.scrollY = delta;
        else event.scrollX = delta;
    }
    event.buttons = message == WM_LBUTTONUP ? 0 : (fingerDown_ ? 1 : 0);
    if (!host->send_phone(event)) cancel(window, host, "phone_input_send_failed");
    if (message == WM_LBUTTONUP) { fingerDown_ = false; ReleaseCapture(); }
    return true;
}

}  // namespace superconnect
#endif
