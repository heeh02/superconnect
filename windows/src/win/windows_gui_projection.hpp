#pragma once

#include "presentation/receiver_presentation.hpp"

#include <cstdint>
#include <string>
#include <string_view>

namespace superconnect {

enum class WindowsGuiState : std::uint8_t {
    disconnected,
    preview,
    connecting,
    presenting,
    recovering,
    terminal,
};

enum class WindowsWirelessSetupState : std::uint8_t {
    disabled,
    unavailable,
    discovering,
    pairing,
    listening,
};

struct WindowsGuiFacts final {
    ReceiverPhase receiverPhase = ReceiverPhase::idle;
    WindowsWirelessSetupState wirelessState = WindowsWirelessSetupState::disabled;
    bool boundedPreviewAvailable = false;
    bool fullscreen = false;
    bool pointerNearExitEdge = false;
    bool keyboardExitRequested = false;
    bool accessibilityExitRequested = false;
};

struct WindowsGuiProjection final {
    WindowsGuiState state = WindowsGuiState::disconnected;
    WindowsWirelessSetupState wirelessState = WindowsWirelessSetupState::disabled;
    bool boundedPreviewVisible = false;
    bool topToolbarVisible = true;
    bool edgeExitAffordanceVisible = false;
    bool keyboardExitReachable = true;
    bool accessibilityExitReachable = true;
    bool wirelessEntryAvailable = false;
    bool runtimeWorkOnUiThread = false;
};

[[nodiscard]] WindowsGuiProjection project_windows_gui(
    const WindowsGuiFacts& facts
) noexcept;
[[nodiscard]] const wchar_t* windows_wireless_setup_copy(
    WindowsWirelessSetupState state
) noexcept;
[[nodiscard]] std::wstring windows_pairing_confirmation_copy(
    std::wstring_view peerDisplayName
);

}  // namespace superconnect
