#include "win/windows_activation_view.hpp"

namespace superconnect {

WindowsActivationRenderModel windows_activation_render_model(
    const EmailActivationSnapshot& activation,
    const WindowsCommercialAccessSnapshot& commercial
) noexcept {
    const auto projection = project_windows_gui({
        .activationState = activation.state,
        .receiverPhase = ReceiverPhase::idle,
        .wirelessState = WindowsWirelessSetupState::disabled,
        .receiverAuthorized = windows_gui_receiver_access_allowed(commercial),
    });
    if (projection.state == WindowsGuiState::locked && commercial.accountDeletionFenced) {
        return {
            projection,
            L"Superconnect",
            commercial.accountDeletionCleanupPartial
                ? L"Account deleted · local cleanup incomplete"
                : L"Account and authorization data deleted",
            commercial.accountDeletionCleanupPartial
                ? L"Server deletion is complete. Some protected local data could not be removed; casting remains locked."
                : L"Casting is locked. A future provider-verified restore must create a fresh account and device binding.",
            L"Casting locked",
        };
    }
    switch (projection.state) {
    case WindowsGuiState::locked:
        return {
            projection,
            L"Superconnect",
            L"Activate Superconnect",
            L"Use the approved checkout or enter the account email. An email code is never a licence key.",
            L"Start activation",
        };
    case WindowsGuiState::requestingEmailCode:
        return {
            projection,
            L"Superconnect",
            L"Requesting email code",
            L"The account service is processing the request. No casting listener is active.",
            L"Cancel",
        };
    case WindowsGuiState::awaitingEmailCode:
        return {
            projection,
            L"Superconnect",
            L"Enter the email code",
            L"Enter the short-lived six-digit code sent by the account service.",
            L"Verify code",
        };
    case WindowsGuiState::accountAuthenticated:
        return {
            projection,
            L"Superconnect",
            L"Account authenticated",
            L"Payment verification and this device's proof are still required before casting.",
            L"Continue",
        };
    case WindowsGuiState::activatedDisconnected:
        return {
            projection,
            L"Superconnect",
            L"Ready to receive",
            L"The signed grant is active. Choose wireless setup or wait for a paired Mac.",
            L"Wireless setup",
        };
    case WindowsGuiState::preview:
        return {
            projection,
            L"Superconnect",
            L"Preview",
            L"A bounded live preview is available before fullscreen presentation.",
            L"Enter full screen",
        };
    case WindowsGuiState::connecting:
        return {
            projection,
            L"Superconnect",
            L"Connecting",
            L"Authenticating the paired device and preparing the receiver.",
            L"Please wait",
        };
    case WindowsGuiState::presenting:
        return {
            projection,
            L"Superconnect",
            L"Presenting",
            L"The authenticated receiver is presenting the current Mac surface.",
            L"Enter full screen",
        };
    case WindowsGuiState::recovering:
        return {
            projection,
            L"Superconnect",
            L"Recovering",
            L"The receiver is recovering the session while preserving fail-closed input ownership.",
            L"Please wait",
        };
    case WindowsGuiState::terminal:
        return {
            projection,
            L"Superconnect",
            L"Receiver stopped",
            L"The receiver reached a terminal state. Check the signed grant and connection.",
            L"Close",
        };
    }
    return {projection};
}

}  // namespace superconnect
