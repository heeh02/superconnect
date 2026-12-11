#pragma once

#include "commercial_sdk.h"

#include <array>
#include <condition_variable>
#include <cstdint>
#include <functional>
#include <memory>
#include <mutex>
#include <optional>
#include <span>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace superconnect {

inline constexpr char kWindowsCommercialRuntimeAudience[] =
    "com.superconnect.windows";

enum class WindowsCommercialRuntimeSelection : std::uint8_t {
    absent,
    malformed,
    configured,
};

struct WindowsCommercialRuntimeConfiguration final {
    std::string serviceOrigin;
    std::string applicationId;
    std::string clientTargetId;
    std::string environment;
    std::string sdkName;
    std::string sdkVersion;
    std::string sdkPlatform;
    std::vector<std::string> trustedHostedFlowOrigins;

    [[nodiscard]] bool trusts(std::string_view url) const noexcept;
    [[nodiscard]] std::optional<std::string> sdk_json(
        std::string_view installationId,
        std::string_view publicKeyThumbprint
    ) const;
};

struct WindowsCommercialRuntimeTrust final {
    std::string environment;
    std::string issuer;
    std::string keyId;
    std::string audience;
    std::vector<std::uint8_t> verificationKeySEC1;
};

struct WindowsCommercialRuntimeConfigurationLoad final {
    WindowsCommercialRuntimeSelection selection = WindowsCommercialRuntimeSelection::absent;
    std::optional<WindowsCommercialRuntimeConfiguration> configuration;
    std::optional<WindowsCommercialRuntimeTrust> trust;
};

enum class WindowsCommercialRuntimeCommand : std::uint32_t {
    ensureAccess = SC_COMMERCIAL_COMMAND_ENSURE_ACCESS,
    manageAccount = SC_COMMERCIAL_COMMAND_MANAGE_ACCOUNT,
    restoreAccess = SC_COMMERCIAL_COMMAND_RESTORE_ACCESS,
};

enum class WindowsCommercialRuntimeAction : std::uint8_t {
    openHostedUrl,
    signDeviceChallenge,
    wait,
    complete,
    upgradeSdk,
};

struct WindowsCommercialRuntimeAccess final {
    std::string status;
    std::vector<std::string> capabilities;
    std::uint64_t issuedAt = 0;
    std::optional<std::uint64_t> validUntil;
    std::optional<std::uint64_t> offlineUntil;
    std::uint64_t entitlementVersion = 0;
    std::uint64_t policyRevision = 0;
    std::optional<std::string> safeReasonCode;
    std::optional<std::string> deviceId;
    std::optional<std::string> licenseEnvelope;
};

struct WindowsCommercialRuntimeOutcome final {
    std::string runtimeSessionId;
    std::uint64_t sessionVersion = 0;
    std::string state;
    WindowsCommercialRuntimeAccess access;
    WindowsCommercialRuntimeAction action = WindowsCommercialRuntimeAction::wait;
    std::string actionValue;
    std::string actionPayload;
    std::uint64_t actionExpiresAt = 0;
};

struct WindowsCommercialRuntimeDevice final {
    std::string installationId;
    std::vector<std::uint8_t> publicKeySEC1;
    std::array<std::uint8_t, 32> thumbprint{};
    std::string thumbprintBase64url;
};

/// One lazy native identity load shared by the access and account-management SDK clients.
/// std::call_once caches both success and failure; signing remains outside this owner.
class WindowsCommercialRuntimeDeviceOwner final {
public:
    using LoadEffect = std::function<std::optional<WindowsCommercialRuntimeDevice>()>;

    explicit WindowsCommercialRuntimeDeviceOwner(LoadEffect loadEffect);
    [[nodiscard]] std::optional<WindowsCommercialRuntimeDevice> load();

private:
    std::once_flag once_;
    LoadEffect loadEffect_;
    std::optional<WindowsCommercialRuntimeDevice> device_;
};

struct WindowsCommercialRuntimeSDK final {
    decltype(&sc_commercial_sdk_abi_version_v1) abiVersion = nullptr;
    decltype(&sc_commercial_client_create_v1) create = nullptr;
    decltype(&sc_commercial_client_perform_v1) perform = nullptr;
    decltype(&sc_commercial_client_accept_device_proof_v1) acceptProof = nullptr;
    decltype(&sc_commercial_device_proof_signing_message_v1) proofMessage = nullptr;
    decltype(&sc_commercial_bytes_free_v1) freeBytes = nullptr;
    decltype(&sc_commercial_client_destroy_v1) destroy = nullptr;

    [[nodiscard]] bool available() const noexcept;
};

struct WindowsCommercialRuntimeHost final {
    std::function<std::optional<WindowsCommercialRuntimeDevice>()> loadDevice;
    std::function<bool(const std::array<std::uint8_t, 32>&)> configureAccess;
    std::function<bool()> restoreGrant;
    std::function<std::optional<std::vector<std::uint8_t>>(
        std::span<const std::uint8_t>)> signMessage;
    std::function<bool(
        std::span<const std::uint8_t>, std::uint64_t, bool)> acceptGrant;
    std::function<void()> lockAccess;
    std::function<void()> revokeAccess;
    std::function<void()> accountDeleted;
    std::function<std::uint64_t()> now;
    std::function<void(std::int32_t)> sdkStatusObserved;
};

class WindowsCommercialRuntime final {
public:
    WindowsCommercialRuntime(
        WindowsCommercialRuntimeConfiguration configuration,
        WindowsCommercialRuntimeTrust trust,
        WindowsCommercialRuntimeSDK sdk,
        WindowsCommercialRuntimeHost host
    );
    ~WindowsCommercialRuntime();

    WindowsCommercialRuntime(const WindowsCommercialRuntime&) = delete;
    WindowsCommercialRuntime& operator=(const WindowsCommercialRuntime&) = delete;

    void set_state_changed(std::function<void()> callback);
    [[nodiscard]] bool can_request() const noexcept;
    [[nodiscard]] bool request(WindowsCommercialRuntimeCommand command);
    void foreground_returned();
    [[nodiscard]] std::optional<std::string> take_hosted_url();
    void disable() noexcept;
    void shutdown() noexcept;

private:
    void worker_loop(std::stop_token token);
    void perform(ScCommercialClientV1* client, WindowsCommercialRuntimeCommand command);
    [[nodiscard]] std::optional<WindowsCommercialRuntimeOutcome> perform_once(
        ScCommercialClientV1* client,
        WindowsCommercialRuntimeCommand command,
        std::int32_t& status
    );
    [[nodiscard]] bool submit_device_proof(
        ScCommercialClientV1* client,
        const WindowsCommercialRuntimeDevice& device,
        const WindowsCommercialRuntimeOutcome& outcome
    );
    void handle_outcome(
        const WindowsCommercialRuntimeOutcome& outcome,
        WindowsCommercialRuntimeCommand command
    );
    void notify_state_changed();

    WindowsCommercialRuntimeConfiguration configuration_;
    WindowsCommercialRuntimeTrust trust_;
    WindowsCommercialRuntimeSDK sdk_;
    WindowsCommercialRuntimeHost host_;
    std::optional<WindowsCommercialRuntimeDevice> device_;
    mutable std::mutex mutex_;
    std::condition_variable_any ready_;
    std::optional<WindowsCommercialRuntimeCommand> pendingCommand_;
    std::optional<WindowsCommercialRuntimeCommand> currentCommand_;
    std::optional<std::string> pendingHostedUrl_;
    std::function<void()> stateChanged_;
    bool inFlight_ = false;
    bool proofAccepted_ = false;
    bool failed_ = false;
    bool stopped_ = false;
    std::jthread worker_;
};

[[nodiscard]] WindowsCommercialRuntimeConfigurationLoad
windows_load_commercial_runtime_configuration();
[[nodiscard]] std::optional<WindowsCommercialRuntimeConfiguration>
parse_windows_commercial_runtime_configuration(std::string_view json);
[[nodiscard]] std::optional<WindowsCommercialRuntimeTrust>
parse_windows_commercial_runtime_trust(std::string_view json);
[[nodiscard]] std::optional<WindowsCommercialRuntimeOutcome>
parse_windows_commercial_runtime_outcome(std::string_view json);
[[nodiscard]] bool windows_commercial_runtime_token_has_key_id(
    std::string_view token,
    std::string_view expectedKeyId
) noexcept;

[[nodiscard]] WindowsCommercialRuntimeSDK windows_linked_commercial_runtime_sdk() noexcept;
[[nodiscard]] WindowsCommercialRuntimeHost make_windows_commercial_runtime_host(
    const WindowsCommercialRuntimeTrust& trust,
    std::shared_ptr<WindowsCommercialRuntimeDeviceOwner> deviceOwner = {}
);
[[nodiscard]] bool windows_open_commercial_runtime_url(std::string_view url);
[[nodiscard]] std::optional<WindowsCommercialRuntimeDevice>
windows_platform_commercial_runtime_device();
[[nodiscard]] std::optional<std::vector<std::uint8_t>>
windows_platform_sign_commercial_runtime_message(std::span<const std::uint8_t> message);

}  // namespace superconnect
