#include "win/windows_commercial_composition.hpp"

#include <utility>

namespace superconnect {

void WindowsCommercialComposition::configure_runtime_selection() {
    const auto runtimeConfiguration = windows_load_commercial_runtime_configuration();
    runtimeSelection_ = runtimeConfiguration.selection;
    if (runtimeSelection_ == WindowsCommercialRuntimeSelection::absent) {
        WindowsCommercialAccessConfig accessConfig{
            configuration_.verificationKeySEC1,
            configuration_.issuer,
            configuration_.audience,
            {},
        };
        windows_commercial_access().configure(std::move(accessConfig));
        pendingTransactionId_ = windows_load_checkout_reference();
        return;
    }

    windows_commercial_access().configure({});
    const auto sdk = windows_linked_commercial_runtime_sdk();
    if (runtimeSelection_ == WindowsCommercialRuntimeSelection::configured
        && runtimeConfiguration.configuration && runtimeConfiguration.trust
        && sdk.available()) {
        const auto sharedDevice = std::make_shared<WindowsCommercialRuntimeDeviceOwner>(
            [] { return windows_platform_commercial_runtime_device(); });
        auto accessHost = make_windows_commercial_runtime_host(
            *runtimeConfiguration.trust, sharedDevice);
        const auto acceptGrant = accessHost.acceptGrant;
        accessHost.acceptGrant = [this, acceptGrant](
            std::span<const std::uint8_t> token,
            std::uint64_t trustedServerTime,
            bool proofAccepted
        ) {
            return runtimeAccountOwner_.accept_grant(
                token, trustedServerTime, proofAccepted, acceptGrant);
        };
        auto managementHost = make_windows_commercial_runtime_host(
            *runtimeConfiguration.trust, sharedDevice);
        managementHost.configureAccess = [](const std::array<std::uint8_t, 32>& thumbprint) {
            return thumbprint != std::array<std::uint8_t, 32>{};
        };
        managementHost.restoreGrant = {};
        managementHost.acceptGrant = {};
        managementHost.accountDeleted = [this] {
            runtimeAccountOwner_.complete_account_deletion([this] {
                if (runtime_) runtime_->disable();
                static_cast<void>(clear_local_account_data_after_delete());
            });
        };
        runtime_ = std::make_unique<WindowsCommercialRuntime>(
            *runtimeConfiguration.configuration,
            *runtimeConfiguration.trust,
            sdk,
            std::move(accessHost)
        );
        managementRuntime_ = std::make_unique<WindowsCommercialRuntime>(
            *runtimeConfiguration.configuration,
            *runtimeConfiguration.trust,
            sdk,
            std::move(managementHost)
        );
    }
}

bool WindowsCommercialComposition::runtime_selected() const noexcept {
    return runtimeSelection_ != WindowsCommercialRuntimeSelection::absent;
}

bool WindowsCommercialComposition::runtime_available() const noexcept {
    return runtime_ && runtime_->can_request();
}

bool WindowsCommercialComposition::management_runtime_available() const noexcept {
    return managementRuntime_ && managementRuntime_->can_request();
}

bool WindowsCommercialComposition::manage_account() {
    if (stopped_ || !runtime_selected() || !management_runtime_available()) return false;
    return managementRuntime_->request(WindowsCommercialRuntimeCommand::manageAccount);
}

void WindowsCommercialComposition::commercial_runtime_foreground_returned() {
    if (!stopped_ && runtime_) runtime_->foreground_returned();
    if (!stopped_ && managementRuntime_) managementRuntime_->foreground_returned();
}

bool WindowsCommercialComposition::open_pending_runtime_hosted_url() {
    if (stopped_) return false;
    const auto open = [](WindowsCommercialRuntime* runtime) {
        if (!runtime) return false;
        const auto url = runtime->take_hosted_url();
        return url && windows_open_commercial_runtime_url(*url);
    };
    const bool accessOpened = open(runtime_.get());
    const bool managementOpened = open(managementRuntime_.get());
    return accessOpened || managementOpened;
}

}  // namespace superconnect
