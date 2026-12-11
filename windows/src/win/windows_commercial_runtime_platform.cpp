#include "win/windows_commercial_runtime.hpp"

#include "commercial/commercial_grant.hpp"
#include "commercial/windows_license_service_wire.hpp"
#include "win/windows_commercial_access.hpp"
#include "win/windows_commercial_fence.hpp"

#include <array>
#include <chrono>
#include <climits>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <utility>

#ifdef _WIN32
#include <shellapi.h>
#include <windows.h>
#endif

namespace superconnect {
namespace {

std::uint64_t unix_now() noexcept {
    const auto now = std::chrono::system_clock::now().time_since_epoch();
    const auto seconds = std::chrono::duration_cast<std::chrono::seconds>(now).count();
    return seconds > 0 ? static_cast<std::uint64_t>(seconds) : 0;
}

#ifdef _WIN32

constexpr std::size_t kMaximumRuntimeConfigurationBytes = 16 * 1024;

std::optional<std::filesystem::path> executable_directory() {
    std::array<wchar_t, 32'768> buffer{};
    const DWORD length = GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length == 0 || length >= buffer.size()) return std::nullopt;
    return std::filesystem::path(std::wstring(buffer.data(), length)).parent_path();
}

std::optional<std::filesystem::path> environment_configuration_path(
    const wchar_t* name,
    bool& selected
) {
    std::array<wchar_t, 32'768> buffer{};
    SetLastError(ERROR_SUCCESS);
    const DWORD length = GetEnvironmentVariableW(
        name, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length > 0 && length < buffer.size()) {
        selected = true;
        return std::filesystem::path(std::wstring(buffer.data(), length));
    }
    if (length >= buffer.size() || GetLastError() != ERROR_ENVVAR_NOT_FOUND) selected = true;
    return std::nullopt;
}

std::optional<std::string> read_configuration(const std::filesystem::path& path) {
    std::error_code error;
    if (!std::filesystem::is_regular_file(path, error) || error
        || std::filesystem::is_symlink(path, error) || error) return std::nullopt;
    const auto size = std::filesystem::file_size(path, error);
    if (error || size == 0 || size > kMaximumRuntimeConfigurationBytes) return std::nullopt;
    std::ifstream input(path, std::ios::binary);
    if (!input) return std::nullopt;
    std::string bytes{std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
    return bytes.size() == size ? std::optional(std::move(bytes)) : std::nullopt;
}

std::optional<std::wstring> wide_url(std::string_view value) {
    if (value.empty() || value.size() > static_cast<std::size_t>(INT_MAX)) return std::nullopt;
    const int length = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
        nullptr, 0);
    if (length <= 0) return std::nullopt;
    std::wstring result(static_cast<std::size_t>(length), L'\0');
    if (MultiByteToWideChar(
            CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
            result.data(), length) != length) return std::nullopt;
    return result;
}

#endif

}  // namespace

WindowsCommercialRuntimeConfigurationLoad windows_load_commercial_runtime_configuration() {
#ifdef _WIN32
    bool explicitlySelected = false;
    auto path = environment_configuration_path(
        L"SC_WINDOWS_COMMERCIAL_RUNTIME_CONFIG", explicitlySelected);
    if (!path && explicitlySelected) return {WindowsCommercialRuntimeSelection::malformed, {}, {}};
    if (!path) {
        const auto directory = executable_directory();
        if (!directory) return {WindowsCommercialRuntimeSelection::absent, {}, {}};
        path = *directory / L"commercial-runtime-config.json";
        std::error_code error;
        if (!std::filesystem::exists(*path, error) && !error) {
            return {WindowsCommercialRuntimeSelection::absent, {}, {}};
        }
    }
    const auto bytes = read_configuration(*path);
    const auto configuration = bytes
        ? parse_windows_commercial_runtime_configuration(*bytes) : std::nullopt;
    if (!configuration) return {WindowsCommercialRuntimeSelection::malformed, {}, {}};

    bool trustExplicitlySelected = false;
    auto trustPath = environment_configuration_path(
        L"SC_WINDOWS_COMMERCIAL_RUNTIME_TRUST_CONFIG", trustExplicitlySelected);
    if (!trustPath && trustExplicitlySelected) {
        return {WindowsCommercialRuntimeSelection::malformed, {}, {}};
    }
    if (!trustPath) {
        const auto directory = executable_directory();
        if (!directory) return {WindowsCommercialRuntimeSelection::malformed, {}, {}};
        trustPath = *directory / L"commercial-runtime-trust-config.json";
    }
    const auto trustBytes = read_configuration(*trustPath);
    const auto trust = trustBytes
        ? parse_windows_commercial_runtime_trust(*trustBytes) : std::nullopt;
    if (!trust || trust->environment != configuration->environment) {
        return {WindowsCommercialRuntimeSelection::malformed, {}, {}};
    }
    return {WindowsCommercialRuntimeSelection::configured, configuration, trust};
#else
    return {};
#endif
}

WindowsCommercialRuntimeSDK windows_linked_commercial_runtime_sdk() noexcept {
#ifdef SUPERCONNECT_WINDOWS_COMMERCIAL_RUNTIME_SDK
    return {
        &sc_commercial_sdk_abi_version_v1,
        &sc_commercial_client_create_v1,
        &sc_commercial_client_perform_v1,
        &sc_commercial_client_accept_device_proof_v1,
        &sc_commercial_device_proof_signing_message_v1,
        &sc_commercial_bytes_free_v1,
        &sc_commercial_client_destroy_v1,
    };
#else
    return {};
#endif
}

WindowsCommercialRuntimeDeviceOwner::WindowsCommercialRuntimeDeviceOwner(LoadEffect loadEffect)
    : loadEffect_(std::move(loadEffect)) {}

std::optional<WindowsCommercialRuntimeDevice> WindowsCommercialRuntimeDeviceOwner::load() {
    std::call_once(once_, [this] {
        device_ = loadEffect_ ? loadEffect_() : std::nullopt;
        loadEffect_ = {};
    });
    return device_;
}

WindowsCommercialRuntimeHost make_windows_commercial_runtime_host(
    const WindowsCommercialRuntimeTrust& trust,
    std::shared_ptr<WindowsCommercialRuntimeDeviceOwner> deviceOwner
) {
    if (!deviceOwner) {
        deviceOwner = std::make_shared<WindowsCommercialRuntimeDeviceOwner>(
            [] { return windows_platform_commercial_runtime_device(); });
    }
    WindowsCommercialRuntimeHost host;
    host.loadDevice = [deviceOwner] { return deviceOwner->load(); };
    host.configureAccess = [trust](const std::array<std::uint8_t, 32>& thumbprint) {
        if (!commercial_verifier_available()) return false;
        WindowsCommercialAccessConfig config{
            trust.verificationKeySEC1,
            trust.issuer,
            trust.audience,
            thumbprint,
        };
        if (!config.configured()) return false;
        windows_commercial_access().configure(std::move(config));
        return true;
    };
    host.restoreGrant = [] { return windows_commercial_access_restore(); };
    host.signMessage = [](std::span<const std::uint8_t> message) {
        return windows_platform_sign_commercial_runtime_message(message);
    };
    host.acceptGrant = [](
        std::span<const std::uint8_t> token,
        std::uint64_t trustedServerTime,
        bool proofAccepted
    ) {
        if (!proofAccepted) return false;
        const auto fence = windows_commercial_fence_owner().issue();
        if (!fence) return false;
        windows_platform_mark_device_proof_completed(*fence);
        return windows_commercial_access().accept_signed_grant(
            *fence, token, unix_now(), trustedServerTime
        );
    };
    host.lockAccess = [] { windows_commercial_access().lock(); };
    host.revokeAccess = [] { windows_commercial_access_revoke(); };
    host.now = unix_now;
    return host;
}

bool windows_open_commercial_runtime_url(std::string_view url) {
#ifdef _WIN32
    if (url.size() < 10 || url.size() > 4096 || url.substr(0, 8) != "https://"
        || url.find_first_of("@\\\r\n\t #") != std::string_view::npos
        || url.find('/', 8) == 8) {
        return false;
    }
    const auto wide = wide_url(url);
    return wide && reinterpret_cast<std::intptr_t>(ShellExecuteW(
        nullptr, L"open", wide->c_str(), nullptr, nullptr, SW_SHOWNORMAL)) > 32;
#else
    static_cast<void>(url);
    return false;
#endif
}

}  // namespace superconnect
