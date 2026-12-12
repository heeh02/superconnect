#include "win/windows_gui_projection.hpp"

namespace superconnect {

WindowsGuiProjection project_windows_gui(const WindowsGuiFacts& facts) noexcept {
    WindowsGuiProjection result;
    result.wirelessState = facts.wirelessState;
    result.topToolbarVisible = !facts.fullscreen;
    result.edgeExitAffordanceVisible = facts.fullscreen
        && (facts.pointerNearExitEdge || facts.keyboardExitRequested
            || facts.accessibilityExitRequested);
    // Escape/F11 and the same native command are exposed to keyboard and assistive technology;
    // the visual edge control is a discoverability affordance, not the only exit path.
    result.keyboardExitReachable = true;
    result.accessibilityExitReachable = true;
    result.runtimeWorkOnUiThread = false;

    switch (facts.receiverPhase) {
    case ReceiverPhase::idle:
    case ReceiverPhase::listening:
        result.state = WindowsGuiState::disconnected;
        break;
    case ReceiverPhase::authenticating:
    case ReceiverPhase::awaitingApproval:
    case ReceiverPhase::preparingMedia:
        result.state = WindowsGuiState::connecting;
        break;
    case ReceiverPhase::awaitingAnchor:
        result.state = facts.boundedPreviewAvailable
            ? WindowsGuiState::preview : WindowsGuiState::connecting;
        break;
    case ReceiverPhase::streaming:
    case ReceiverPhase::degraded:
        result.state = WindowsGuiState::presenting;
        break;
    case ReceiverPhase::recovering:
        result.state = WindowsGuiState::recovering;
        break;
    case ReceiverPhase::failed:
        result.state = WindowsGuiState::terminal;
        break;
    }

    result.boundedPreviewVisible = !facts.fullscreen
        && (result.state == WindowsGuiState::preview
            || result.state == WindowsGuiState::presenting
            || result.state == WindowsGuiState::recovering);
    result.wirelessEntryAvailable = result.state == WindowsGuiState::disconnected
        && facts.wirelessState != WindowsWirelessSetupState::disabled;
    return result;
}

const wchar_t* windows_wireless_setup_copy(WindowsWirelessSetupState state) noexcept {
    switch (state) {
    case WindowsWirelessSetupState::disabled: return L"Wireless setup · Disabled";
    case WindowsWirelessSetupState::unavailable: return L"Wireless setup · Unavailable";
    case WindowsWirelessSetupState::discovering: return L"Wireless setup · Discovering";
    case WindowsWirelessSetupState::pairing: return L"Wireless setup · Pairing";
    case WindowsWirelessSetupState::listening: return L"Wireless setup · Listening";
    }
    return L"Wireless setup · Unavailable";
}

std::wstring windows_pairing_confirmation_copy(std::wstring_view peerDisplayName) {
    std::wstring name;
    for (const auto ch : peerDisplayName) {
        if (name.size() >= 48) return {};
        if (ch < 0x20 || (ch >= 0x7f && ch <= 0x9f)
            || (ch >= 0x2028 && ch <= 0x202e) || (ch >= 0x2066 && ch <= 0x2069)) return {};
        name.push_back(ch);
    }
    if (name.find_first_not_of(L' ') == std::wstring::npos) return {};
    return L"“" + name + L"” 请求与这台 Windows 设备配对。\n\n请核对设备名称，只允许你认识的设备。";
}

}  // namespace superconnect
