#include "win/windows_commercial_runtime.hpp"

#include "commercial/windows_license_service_wire.hpp"
#include "win/windows_commercial_storage.hpp"

#include <algorithm>
#include <utility>

namespace superconnect {
namespace {

bool is_account_deleted_completion(
    const WindowsCommercialRuntimeOutcome& outcome,
    WindowsCommercialRuntimeCommand command
) noexcept {
    const auto& access = outcome.access;
    return command == WindowsCommercialRuntimeCommand::manageAccount
        && outcome.state == "revoked" && access.status == "revoked"
        && access.safeReasonCode && *access.safeReasonCode == "account_deleted"
        && outcome.action == WindowsCommercialRuntimeAction::complete
        && access.capabilities.empty() && !access.licenseEnvelope && !access.deviceId
        && !access.validUntil && !access.offlineUntil && access.issuedAt > 0
        && access.entitlementVersion == 0 && access.policyRevision == 0;
}

}  // namespace

bool WindowsCommercialRuntimeSDK::available() const noexcept {
    return abiVersion && create && perform && acceptProof && proofMessage && freeBytes && destroy;
}

WindowsCommercialRuntime::WindowsCommercialRuntime(
    WindowsCommercialRuntimeConfiguration configuration,
    WindowsCommercialRuntimeTrust trust,
    WindowsCommercialRuntimeSDK sdk,
    WindowsCommercialRuntimeHost host
) : configuration_(std::move(configuration)),
    trust_(std::move(trust)),
    sdk_(sdk),
    host_(std::move(host)),
    worker_([this](std::stop_token token) { worker_loop(token); }) {}

WindowsCommercialRuntime::~WindowsCommercialRuntime() {
    shutdown();
}

void WindowsCommercialRuntime::set_state_changed(std::function<void()> callback) {
    std::scoped_lock lock(mutex_);
    stateChanged_ = std::move(callback);
}

bool WindowsCommercialRuntime::can_request() const noexcept {
    std::scoped_lock lock(mutex_);
    return !stopped_ && !failed_ && !inFlight_ && !pendingCommand_;
}

bool WindowsCommercialRuntime::request(WindowsCommercialRuntimeCommand command) {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || failed_ || inFlight_ || pendingCommand_
            || (currentCommand_ && *currentCommand_ != command)) return false;
        currentCommand_ = command;
        pendingCommand_ = command;
        inFlight_ = true;
        proofAccepted_ = false;
    }
    ready_.notify_one();
    return true;
}

void WindowsCommercialRuntime::foreground_returned() {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || failed_ || inFlight_ || pendingCommand_ || !currentCommand_) return;
        pendingCommand_ = currentCommand_;
        inFlight_ = true;
    }
    ready_.notify_one();
}

std::optional<std::string> WindowsCommercialRuntime::take_hosted_url() {
    std::scoped_lock lock(mutex_);
    auto result = std::move(pendingHostedUrl_);
    pendingHostedUrl_.reset();
    return result;
}

void WindowsCommercialRuntime::disable() noexcept {
    {
        std::scoped_lock lock(mutex_);
        stopped_ = true;
        pendingCommand_.reset();
        currentCommand_.reset();
        pendingHostedUrl_.reset();
    }
    worker_.request_stop();
    ready_.notify_all();
}

void WindowsCommercialRuntime::shutdown() noexcept {
    disable();
    if (worker_.joinable() && worker_.get_id() != std::this_thread::get_id()) worker_.join();
}

void WindowsCommercialRuntime::worker_loop(std::stop_token token) {
    ScCommercialClientV1* client = nullptr;
    if (!sdk_.available() || sdk_.abiVersion() != 1 || !host_.loadDevice
        || !(device_ = host_.loadDevice()) || !host_.configureAccess
        || !host_.configureAccess(device_->thumbprint)) {
        if (host_.lockAccess) host_.lockAccess();
        {
            std::scoped_lock lock(mutex_);
            failed_ = true;
            inFlight_ = false;
            pendingCommand_.reset();
        }
        notify_state_changed();
        return;
    }
    if (host_.restoreGrant) static_cast<void>(host_.restoreGrant());
    const auto config = configuration_.sdk_json(
        device_->installationId, device_->thumbprintBase64url
    );
    if (!config || sdk_.create(
            reinterpret_cast<const std::uint8_t*>(config->data()), config->size(), &client)
            != SC_COMMERCIAL_OK || client == nullptr) {
        if (client) sdk_.destroy(client);
        if (host_.lockAccess) host_.lockAccess();
        {
            std::scoped_lock lock(mutex_);
            failed_ = true;
            inFlight_ = false;
            pendingCommand_.reset();
        }
        notify_state_changed();
        return;
    }

    while (!token.stop_requested()) {
        std::optional<WindowsCommercialRuntimeCommand> command;
        {
            std::unique_lock lock(mutex_);
            ready_.wait(lock, token, [this] { return stopped_ || pendingCommand_.has_value(); });
            if (token.stop_requested() || stopped_) break;
            command = pendingCommand_;
            pendingCommand_.reset();
        }
        if (command) perform(client, *command);
        {
            std::scoped_lock lock(mutex_);
            inFlight_ = false;
        }
        notify_state_changed();
    }
    sdk_.destroy(client);
}

void WindowsCommercialRuntime::perform(
    ScCommercialClientV1* client,
    WindowsCommercialRuntimeCommand command
) {
    for (unsigned step = 0; step < 3; ++step) {
        std::int32_t status = SC_COMMERCIAL_INTERNAL_ERROR;
        const auto outcome = perform_once(client, command, status);
        if (!outcome) {
            if (status != SC_COMMERCIAL_TRANSPORT_REJECTED
                && status != SC_COMMERCIAL_TRANSPORT_UNAVAILABLE
                && host_.lockAccess) host_.lockAccess();
            return;
        }
        if (outcome->action == WindowsCommercialRuntimeAction::signDeviceChallenge) {
            if (!device_ || !host_.now || outcome->actionExpiresAt <= host_.now()
                || !submit_device_proof(client, *device_, *outcome)) {
                if (host_.lockAccess) host_.lockAccess();
                return;
            }
            proofAccepted_ = true;
            continue;
        }
        handle_outcome(*outcome, command);
        return;
    }
    if (host_.lockAccess) host_.lockAccess();
}

std::optional<WindowsCommercialRuntimeOutcome> WindowsCommercialRuntime::perform_once(
    ScCommercialClientV1* client,
    WindowsCommercialRuntimeCommand command,
    std::int32_t& status
) {
    ScCommercialBytesV1 bytes{};
    status = sdk_.perform(client, static_cast<std::uint32_t>(command), &bytes);
    std::optional<WindowsCommercialRuntimeOutcome> result;
    if (status == SC_COMMERCIAL_OK) {
        if (bytes.data && bytes.len != 0 && bytes.len <= 64 * 1024) {
            result = parse_windows_commercial_runtime_outcome(std::string_view(
                reinterpret_cast<const char*>(bytes.data), bytes.len
            ));
        }
        if (!result) status = SC_COMMERCIAL_PROTOCOL_ERROR;
    }
    if (host_.sdkStatusObserved) {
        try { host_.sdkStatusObserved(status); } catch (...) {}
    }
    sdk_.freeBytes(&bytes);
    return result;
}

bool WindowsCommercialRuntime::submit_device_proof(
    ScCommercialClientV1* client,
    const WindowsCommercialRuntimeDevice& device,
    const WindowsCommercialRuntimeOutcome& outcome
) {
    if (!host_.signMessage || device.publicKeySEC1.size() != 65
        || device.publicKeySEC1.front() != 0x04) return false;
    ScCommercialBytesV1 signingBytes{};
    const auto helperStatus = sdk_.proofMessage(
        outcome.actionPayload.data(), outcome.actionPayload.size(),
        trust_.audience.data(), trust_.audience.size(),
        device.publicKeySEC1.data(), device.publicKeySEC1.size(), &signingBytes
    );
    if (helperStatus != SC_COMMERCIAL_OK || !signingBytes.data || signingBytes.len == 0
        || signingBytes.len > 4096) {
        sdk_.freeBytes(&signingBytes);
        return false;
    }
    auto signature = host_.signMessage(std::span<const std::uint8_t>(
        signingBytes.data, signingBytes.len
    ));
    sdk_.freeBytes(&signingBytes);
    if (!signature) return false;
    const auto publicKey = windows_base64url_encode(device.publicKeySEC1);
    const auto signatureText = windows_base64url_encode(*signature);
    windows_commercial_wipe(*signature);
    if (!publicKey || !signatureText) return false;
    return sdk_.acceptProof(
        client, outcome.actionValue.data(), outcome.actionValue.size(),
        publicKey->data(), publicKey->size(), signatureText->data(), signatureText->size()
    ) == SC_COMMERCIAL_OK;
}

void WindowsCommercialRuntime::handle_outcome(
    const WindowsCommercialRuntimeOutcome& outcome,
    WindowsCommercialRuntimeCommand command
) {
    {
        std::scoped_lock lock(mutex_);
        if (stopped_ || !currentCommand_ || *currentCommand_ != command) return;
    }
    if (is_account_deleted_completion(outcome, command)) {
        if (host_.accountDeleted) host_.accountDeleted();
        else if (host_.lockAccess) host_.lockAccess();
        disable();
        return;
    }
    if (outcome.action == WindowsCommercialRuntimeAction::openHostedUrl) {
        if (!host_.now || outcome.actionExpiresAt <= host_.now()
            || !configuration_.trusts(outcome.actionValue)) {
            if (host_.lockAccess) host_.lockAccess();
            return;
        }
        std::scoped_lock lock(mutex_);
        pendingHostedUrl_ = outcome.actionValue;
        return;
    }
    if (outcome.state == "revoked" || outcome.access.status == "revoked") {
        if (host_.revokeAccess) host_.revokeAccess();
    } else if (command != WindowsCommercialRuntimeCommand::manageAccount
               && outcome.action == WindowsCommercialRuntimeAction::complete
               && (outcome.state == "active" || outcome.state == "grace")
               && (outcome.access.status == "active" || outcome.access.status == "grace")) {
        const bool screenCast = std::find(
            outcome.access.capabilities.begin(), outcome.access.capabilities.end(), "screen_cast"
        ) != outcome.access.capabilities.end();
        const bool identity = device_ && outcome.access.deviceId
            && *outcome.access.deviceId == device_->installationId;
        const bool token = outcome.access.licenseEnvelope
            && windows_commercial_runtime_token_has_key_id(
                *outcome.access.licenseEnvelope, trust_.keyId
            );
        if (!screenCast || !identity || !token || !proofAccepted_ || !host_.acceptGrant
            || !host_.acceptGrant(
                std::span<const std::uint8_t>(
                    reinterpret_cast<const std::uint8_t*>(outcome.access.licenseEnvelope->data()),
                    outcome.access.licenseEnvelope->size()),
                outcome.access.issuedAt, proofAccepted_)) {
            if (host_.lockAccess) host_.lockAccess();
            return;
        }
        std::scoped_lock lock(mutex_);
        currentCommand_.reset();
        proofAccepted_ = false;
    } else if (outcome.action == WindowsCommercialRuntimeAction::complete
               || outcome.action == WindowsCommercialRuntimeAction::upgradeSdk) {
        if (host_.lockAccess) host_.lockAccess();
        std::scoped_lock lock(mutex_);
        currentCommand_.reset();
        proofAccepted_ = false;
    }
}

void WindowsCommercialRuntime::notify_state_changed() {
    std::function<void()> callback;
    {
        std::scoped_lock lock(mutex_);
        callback = stateChanged_;
    }
    if (callback) {
        try { callback(); } catch (...) {}
    }
}

}  // namespace superconnect
