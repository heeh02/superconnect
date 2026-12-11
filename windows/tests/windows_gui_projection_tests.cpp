#include "presentation/receiver_layout.hpp"
#include "win/windows_activation_view.hpp"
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

WindowsGuiProjection project(EmailActivationState activation, ReceiverPhase phase,
                             bool authorized = true, bool fullscreen = false) {
    return project_windows_gui({
        .activationState = activation,
        .receiverPhase = phase,
        .wirelessState = WindowsWirelessSetupState::listening,
        .receiverAuthorized = authorized,
        .boundedPreviewAvailable = phase == ReceiverPhase::awaitingAnchor
            || phase == ReceiverPhase::streaming,
        .fullscreen = fullscreen,
    });
}

void projects_activation_and_runtime_states() {
    require(project(EmailActivationState::locked, ReceiverPhase::idle, false).state
                == WindowsGuiState::locked,
            "locked projects to locked");
    require(project(EmailActivationState::requestingEmailCode, ReceiverPhase::idle, false).state
                == WindowsGuiState::requestingEmailCode,
            "requesting email code is visible");
    require(project(EmailActivationState::awaitingEmailCode, ReceiverPhase::idle, false).state
                == WindowsGuiState::awaitingEmailCode,
            "awaiting email code is visible");
    require(project(EmailActivationState::accountAuthenticated, ReceiverPhase::idle, false).state
                == WindowsGuiState::accountAuthenticated,
            "account authentication does not imply grant");
    require(project(EmailActivationState::authorized, ReceiverPhase::listening).state
                == WindowsGuiState::activatedDisconnected,
            "authorized disconnected state is explicit");
    require(project(EmailActivationState::authorized, ReceiverPhase::awaitingAnchor).state
                == WindowsGuiState::preview,
            "bounded preview is explicit before presentation");
    require(project(EmailActivationState::authorized, ReceiverPhase::authenticating).state
                == WindowsGuiState::connecting,
            "authenticating projects to connecting");
    require(project(EmailActivationState::authorized, ReceiverPhase::streaming).state
                == WindowsGuiState::presenting,
            "streaming projects to presenting");
    require(project(EmailActivationState::authorized, ReceiverPhase::recovering).state
                == WindowsGuiState::recovering,
            "recovery projects to recovering");
    require(project(EmailActivationState::authorized, ReceiverPhase::failed).state
                == WindowsGuiState::terminal,
            "failed receiver projects to terminal");
}

void native_activation_view_consumes_actual_snapshots() {
    WindowsCommercialAccessSnapshot lockedCommercial;
    EmailActivationSnapshot activation;
    const std::array<std::pair<EmailActivationState, WindowsGuiState>, 5> lockedStates{{
        {EmailActivationState::locked, WindowsGuiState::locked},
        {EmailActivationState::requestingEmailCode, WindowsGuiState::requestingEmailCode},
        {EmailActivationState::awaitingEmailCode, WindowsGuiState::awaitingEmailCode},
        {EmailActivationState::accountAuthenticated, WindowsGuiState::accountAuthenticated},
        {EmailActivationState::deletingAccount, WindowsGuiState::accountAuthenticated},
    }};
    for (const auto [state, expected] : lockedStates) {
        activation.state = state;
        const auto model = windows_activation_render_model(activation, lockedCommercial);
        require(model.projection.state == expected,
                "native activation card projects the live activation snapshot");
        require(model.headline != nullptr && model.detail != nullptr && model.action != nullptr,
                "native activation card has state-specific copy");
    }

    WindowsCommercialAccessSnapshot authorizedCommercial;
    authorizedCommercial.state = WindowsCommercialAccessState::authorized;
    authorizedCommercial.authorized = true;
    authorizedCommercial.fenceBound = true;
    authorizedCommercial.listenerFence = {.operation = 9, .generation = 9};
    activation.state = EmailActivationState::locked;
    const auto authorized = windows_activation_render_model(
        activation, authorizedCommercial);
    require(authorized.projection.state == WindowsGuiState::activatedDisconnected,
            "native receiver card consumes the accepted commercial snapshot");
    require(authorized.projection.wirelessEntryAvailable,
            "native receiver card exposes wireless setup only when authorized");

    authorizedCommercial.authorized = false;
    authorizedCommercial.fenceBound = false;
    authorizedCommercial.state = WindowsCommercialAccessState::revoked;
    activation.state = EmailActivationState::authorized;
    const auto revoked = windows_activation_render_model(activation, authorizedCommercial);
    require(revoked.projection.state == WindowsGuiState::locked,
            "native receiver card renders revoked grants as locked");
    authorizedCommercial.accountDeletionFenced = true;
    authorizedCommercial.accountDeletionCleanupPartial = true;
    activation.state = EmailActivationState::locked;
    const auto partialDeletion = windows_activation_render_model(
        activation, authorizedCommercial);
    require(std::wstring_view(partialDeletion.headline).find(L"cleanup incomplete")
                != std::wstring_view::npos
                && std::wstring_view(partialDeletion.detail).find(L"casting remains locked")
                    != std::wstring_view::npos,
            "durable deletion fence surfaces partial local cleanup while locked");
    require(std::wstring_view(kWindowsAccountDeletionLabel) == L"删除账号与授权数据",
            "authenticated settings expose the required destructive action");
    require(std::wstring_view(kWindowsAccountManagementLabel) == L"管理账号",
            "runtime settings expose account management without deletion wording");
    const std::wstring_view confirmation(kWindowsAccountDeletionConfirmation);
    require(confirmation.find(L"服务器确认后") != std::wstring_view::npos
                && confirmation.find(L"不会申请 Store 或 Paddle 退款")
                    != std::wstring_view::npos
                && confirmation.find(L"法律要求保留") != std::wstring_view::npos,
            "destructive confirmation states the server gate and retention boundary");
}

void missing_commercial_fence_relocks_live_projection() {
    WindowsCommercialAccessSnapshot missingFence;
    missingFence.state = WindowsCommercialAccessState::authorized;
    missingFence.authorized = true;
    missingFence.fenceBound = false;
    EmailActivationSnapshot activation;
    activation.state = EmailActivationState::authorized;

    const auto model = windows_activation_render_model(activation, missingFence);
    require(model.projection.state == WindowsGuiState::locked,
            "missing commercial fence must relock the activation projection");
    require(!model.projection.wirelessEntryAvailable,
            "missing commercial fence must disable wireless entry");
}

void keeps_fullscreen_chrome_and_wireless_states_explicit() {
    const auto windowed = project(
        EmailActivationState::authorized, ReceiverPhase::streaming, true, false);
    require(windowed.topToolbarVisible && windowed.boundedPreviewVisible,
            "windowed presenting keeps bounded preview and chrome");
    const auto disconnected = project(
        EmailActivationState::authorized, ReceiverPhase::listening, true, false);
    require(disconnected.wirelessEntryAvailable
                && disconnected.wirelessState == WindowsWirelessSetupState::listening,
            "disconnected wireless entry projects its typed state");

    const auto fullscreen = project(
        EmailActivationState::authorized, ReceiverPhase::streaming, true, true);
    require(!fullscreen.topToolbarVisible && !fullscreen.boundedPreviewVisible,
            "fullscreen contains no persistent top toolbar or preview chrome");
    require(fullscreen.keyboardExitReachable && fullscreen.accessibilityExitReachable,
            "fullscreen exit remains keyboard and accessibility reachable");
    require(!project(EmailActivationState::authorized, ReceiverPhase::idle, false)
                .wirelessEntryAvailable,
            "locked state cannot expose a wireless entry");
    require(project(EmailActivationState::authorized, ReceiverPhase::idle, false).state
                == WindowsGuiState::locked,
            "revoked commercial access projects an authorized activation back to locked");
    const std::array<std::pair<WindowsWirelessSetupState, std::wstring_view>, 5> wirelessStates{{
        {WindowsWirelessSetupState::disabled, L"Disabled"},
        {WindowsWirelessSetupState::unavailable, L"Unavailable"},
        {WindowsWirelessSetupState::discovering, L"Discovering"},
        {WindowsWirelessSetupState::pairing, L"Pairing"},
        {WindowsWirelessSetupState::listening, L"Listening"},
    }};
    for (const auto [state, copy] : wirelessStates) {
        require(std::wstring_view(windows_wireless_setup_copy(state)).find(copy)
                    != std::wstring_view::npos,
                "wireless state has explicit copy");
    }
}

void pairing_copy_uses_actual_peer_and_neutral_device_language() {
    const auto copy = windows_pairing_confirmation_copy(L"Linux workstation");
    const std::wstring_view text(copy);
    require(text.find(L"Linux workstation") != std::wstring_view::npos,
            "pairing copy includes the actual peer display name");
    require(text.find(L"pair with this Windows receiver") != std::wstring_view::npos,
            "pairing copy describes neutral receiver pairing");
    require(text.find(L"device you recognize") != std::wstring_view::npos,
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
    require(windows_restore_purchase_visible(true, true, false, false),
            "Runtime Supporter must expose visible Restore for legitimate all-device refresh");
    require(!windows_restore_purchase_visible(true, true, false, true)
                && !windows_restore_purchase_visible(true, true, true, false)
                && !windows_restore_purchase_visible(true, false, false, false)
                && windows_restore_purchase_visible(false, false, false, false),
            "Restore projection preserves fullscreen, all-device and legacy visibility");
    projects_activation_and_runtime_states();
    native_activation_view_consumes_actual_snapshots();
    missing_commercial_fence_relocks_live_projection();
    keeps_fullscreen_chrome_and_wireless_states_explicit();
    pairing_copy_uses_actual_peer_and_neutral_device_language();
    edge_exit_is_hidden_until_intentional_and_keyboard_reachable();
    std::cout << "ok: Windows GUI projection is typed, bounded and receiver-only\n";
}
