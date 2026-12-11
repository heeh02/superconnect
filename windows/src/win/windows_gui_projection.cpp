#include "win/windows_gui_projection.hpp"

#include "win/windows_commercial_access.hpp"

namespace superconnect {
namespace {

WindowsGuiState activation_state(EmailActivationState state) noexcept {
    switch (state) {
    case EmailActivationState::locked:
        return WindowsGuiState::locked;
    case EmailActivationState::requestingEmailCode:
    case EmailActivationState::verifyingEmailCode:
    case EmailActivationState::openingDirectCheckout:
        return WindowsGuiState::requestingEmailCode;
    case EmailActivationState::awaitingEmailCode:
        return WindowsGuiState::awaitingEmailCode;
    case EmailActivationState::accountAuthenticated:
    case EmailActivationState::verifyingPaymentOrRestore:
    case EmailActivationState::enrollingDevice:
    case EmailActivationState::refreshingGrant:
    case EmailActivationState::deletingAccount:
        return WindowsGuiState::accountAuthenticated;
    case EmailActivationState::authorized:
        return WindowsGuiState::activatedDisconnected;
    }
    return WindowsGuiState::locked;
}

}  // namespace

bool windows_gui_receiver_access_allowed(
    const WindowsCommercialAccessSnapshot& commercial
) noexcept {
    return commercial.state == WindowsCommercialAccessState::authorized
        && commercial.authorized
        && commercial.fenceBound
        && commercial.listenerFence.valid();
}

WindowsGuiProjection project_windows_gui(const WindowsGuiFacts& facts) noexcept {
    WindowsGuiProjection result;
    result.wirelessState = facts.receiverAuthorized
        ? facts.wirelessState : WindowsWirelessSetupState::disabled;
    result.topToolbarVisible = !facts.fullscreen;
    result.edgeExitAffordanceVisible = facts.fullscreen
        && (facts.pointerNearExitEdge || facts.keyboardExitRequested
            || facts.accessibilityExitRequested);
    // Escape/F11 and the same native command are exposed to keyboard and assistive technology;
    // the visual edge control is a discoverability affordance, not the only exit path.
    result.keyboardExitReachable = true;
    result.accessibilityExitReachable = true;
    result.runtimeWorkOnUiThread = false;

    const auto activation = activation_state(facts.activationState);
    if (!facts.receiverAuthorized && facts.activationState == EmailActivationState::authorized) {
        result.state = WindowsGuiState::locked;
    } else if (!facts.receiverAuthorized && activation != WindowsGuiState::locked) {
        result.state = activation;
    } else if (!facts.receiverAuthorized) {
        result.state = WindowsGuiState::locked;
    } else {
        switch (facts.receiverPhase) {
        case ReceiverPhase::idle:
        case ReceiverPhase::listening:
            result.state = WindowsGuiState::activatedDisconnected;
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
    }

    result.boundedPreviewVisible = !facts.fullscreen
        && (result.state == WindowsGuiState::preview
            || result.state == WindowsGuiState::presenting
            || result.state == WindowsGuiState::recovering);
    result.wirelessEntryAvailable = facts.receiverAuthorized
        && result.state == WindowsGuiState::activatedDisconnected;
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
    return std::wstring(peerDisplayName)
        + L" wants to pair with this Windows receiver.\n\n"
        + L"Allow pairing? Only approve a device you recognize.";
}

}  // namespace superconnect
