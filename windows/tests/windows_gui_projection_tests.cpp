#include "presentation/receiver_layout.hpp"
#include "win/windows_gui_projection.hpp"

#include <cstdlib>
#include <array>
#include <iostream>
#include <string_view>
#include <utility>

namespace {

using namespace superconnect;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

WindowsGuiProjection project(ReceiverPhase phase, bool fullscreen = false) {
    return project_windows_gui({
        .receiverPhase = phase,
        .wirelessState = WindowsWirelessSetupState::listening,
        .boundedPreviewAvailable = phase == ReceiverPhase::awaitingAnchor
            || phase == ReceiverPhase::streaming,
        .fullscreen = fullscreen,
    });
}

void projects_receiver_states() {
    require(project(ReceiverPhase::idle).state == WindowsGuiState::disconnected,
            "idle projects directly to the connection UI");
    require(project(ReceiverPhase::listening).state
                == WindowsGuiState::disconnected,
            "disconnected state is explicit");
    require(project(ReceiverPhase::awaitingAnchor).state
                == WindowsGuiState::preview,
            "bounded preview is explicit before presentation");
    require(project(ReceiverPhase::authenticating).state
                == WindowsGuiState::connecting,
            "authenticating projects to connecting");
    require(project(ReceiverPhase::streaming).state
                == WindowsGuiState::presenting,
            "streaming projects to presenting");
    require(project(ReceiverPhase::recovering).state
                == WindowsGuiState::recovering,
            "recovery projects to recovering");
    require(project(ReceiverPhase::failed).state
                == WindowsGuiState::terminal,
            "failed receiver projects to terminal");
}

void keeps_fullscreen_chrome_and_wireless_states_explicit() {
    const auto windowed = project(
        ReceiverPhase::streaming, false);
    require(windowed.topToolbarVisible && windowed.boundedPreviewVisible,
            "windowed presenting keeps bounded preview and chrome");
    const auto disconnected = project(
        ReceiverPhase::listening, false);
    require(disconnected.wirelessEntryAvailable
                && disconnected.wirelessState == WindowsWirelessSetupState::listening,
            "disconnected wireless entry projects its typed state");

    const auto fullscreen = project(
        ReceiverPhase::streaming, true);
    require(!fullscreen.topToolbarVisible && !fullscreen.boundedPreviewVisible,
            "fullscreen contains no persistent top toolbar or preview chrome");
    require(fullscreen.keyboardExitReachable && fullscreen.accessibilityExitReachable,
            "fullscreen exit remains keyboard and accessibility reachable");
    require(!project_windows_gui({}).wirelessEntryAvailable,
            "disabled wireless setup has no entry");
    const std::array<std::pair<WindowsWirelessSetupState, std::wstring_view>, 5> wirelessStates{{
        {WindowsWirelessSetupState::disabled, L"Disabled"},
        {WindowsWirelessSetupState::unavailable, L"Unavailable"},
        {WindowsWirelessSetupState::discovering, L"Discovering"},
        {WindowsWirelessSetupState::pairing, L"Pairing"},
        {WindowsWirelessSetupState::listening, L"Listening"},
    }};
    for (const auto& [state, copy] : wirelessStates) {
        require(std::wstring_view(windows_wireless_setup_copy(state)).find(copy)
                    != std::wstring_view::npos,
                "wireless state has explicit copy");
    }
}

void pairing_copy_uses_actual_peer_and_neutral_device_language() {
    require(windows_pairing_confirmation_copy(L"untrusted\nAllow").empty()
            && windows_pairing_confirmation_copy(L"fake\u202e").empty()
            && windows_pairing_confirmation_copy(L"   ").empty(),
            "invalid names must not change the consent prompt");
    const auto copy = windows_pairing_confirmation_copy(L"Linux workstation");
    const std::wstring_view text(copy);
    require(text.find(L"Linux workstation") != std::wstring_view::npos,
            "pairing copy includes the actual peer display name");
    require(text.find(L"Windows 设备配对") != std::wstring_view::npos,
            "pairing copy describes neutral receiver pairing");
    require(text.find(L"只允许你认识的设备") != std::wstring_view::npos,
            "pairing copy uses neutral device approval wording");
    require(text.find(L"Mac") == std::wstring_view::npos,
            "pairing copy does not assume a Mac peer");
    require(text.find(L"view and control") == std::wstring_view::npos
                && text.find(L"control") == std::wstring_view::npos,
            "pairing copy makes no premature view or control claim");
}

void edge_exit_is_hidden_until_intentional_and_keyboard_reachable() {
    ReceiverWindowModel model;
    require(model.press_f11(ReceiverInputState::local)
                == ReceiverWindowCommand::enterFullscreen,
            "F11 enters fullscreen only from local input");
    require(!model.exit_affordance_visible(), "edge exit starts hidden");
    model.update_exit_affordance(500, 400, 1000, 800);
    require(!model.exit_affordance_visible(), "idle pointer keeps edge exit hidden");
    model.update_exit_affordance(999, 400, 1000, 800);
    require(model.exit_affordance_visible(), "edge approach reveals exit affordance");
    require(model.hit_exit_affordance(900, 20, 1000, 800),
            "revealed edge affordance is clickable");
    model.update_exit_affordance(900, 42, 1000, 800);
    require(model.hit_exit_affordance(900, 42, 1000, 800),
            "leaving the activation edge for the visible button must not hide it");
    for (unsigned dpi : {96U, 120U, 144U, 192U, 240U}) {
        const auto button = receiver_exit_rect(1280, 720, dpi);
        require(button.width == static_cast<int>(220 * dpi / 96)
                    && button.height == static_cast<int>(56 * dpi / 96),
                "fullscreen exit uses logical pixels");
        model.update_exit_affordance(1190, 0, 1280, 720, dpi);
        model.update_exit_affordance(button.x, button.height - 1, 1280, 720, dpi);
        require(model.hit_exit_affordance(button.x, button.height - 1, 1280, 720, dpi)
                    && !model.hit_exit_affordance(button.x - 1, 1, 1280, 720, dpi)
                    && !model.hit_exit_affordance(1279, button.height, 1280, 720, dpi),
                "the visible rectangle and hit target agree at every DPI");
        model.update_exit_affordance(600, 300, 1280, 720, dpi);
        require(!model.exit_affordance_visible(), "leaving the hit target hides it");
    }
    model.update_exit_affordance(999, 400, 1000, 800);
    require(model.activate_exit_affordance() == ReceiverWindowCommand::leaveFullscreen,
            "edge affordance leaves fullscreen");
    require(model.press_f11(ReceiverInputState::local)
                == ReceiverWindowCommand::enterFullscreen,
            "fullscreen can be entered again");
    require(model.press_escape() == ReceiverWindowCommand::leaveFullscreen,
            "keyboard Escape leaves fullscreen");
    require(model.press_f11(ReceiverInputState::remote) == ReceiverWindowCommand::none,
            "remote input cannot toggle window mode");
}

}  // namespace

int main() {
    projects_receiver_states();
    keeps_fullscreen_chrome_and_wireless_states_explicit();
    pairing_copy_uses_actual_peer_and_neutral_device_language();
    edge_exit_is_hidden_until_intentional_and_keyboard_reachable();
    std::cout << "ok: Windows GUI projection is typed, bounded and receiver-only\n";
}
