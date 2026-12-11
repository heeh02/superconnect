#pragma once

#include <cstddef>
#include <cstdint>
#include <functional>
#include <mutex>
#include <optional>
#include <string>
#include <string_view>
#include <thread>
#include <vector>

namespace superconnect {

struct WindowsCommercialHTTPResult final {
    bool success = false;
    std::uint32_t status = 0;
    std::string body;
};

using WindowsCommercialHTTPCompletion = std::function<void(WindowsCommercialHTTPResult)>;

/// The account-session owner already returns the complete `Bearer <token>` value. This helper
/// preserves it as-is when constructing the HTTP header and rejects an accidental second prefix.
[[nodiscard]] std::string windows_commercial_authorization_header(
    std::string_view accountBearer
);

/// A canonical deletion response may omit Content-Length. Any declared non-zero length or any
/// readable response byte rejects the response.
[[nodiscard]] bool windows_commercial_empty_204_response(
    std::uint32_t status,
    std::optional<std::uint32_t> contentLength,
    std::uint32_t availableBytes
) noexcept;

/// Small Windows-owned WinHTTP effect. Each request is a bounded worker and completions are
/// delivered after the response is fully read; there is no retry or application-level queue.
class WindowsCommercialHTTP final {
public:
    explicit WindowsCommercialHTTP(std::string origin);
    ~WindowsCommercialHTTP();

    WindowsCommercialHTTP(const WindowsCommercialHTTP&) = delete;
    WindowsCommercialHTTP& operator=(const WindowsCommercialHTTP&) = delete;

    [[nodiscard]] bool start_post(
        std::string_view path,
        std::string bearer,
        std::string body,
        std::size_t maximumRequestBytes,
        std::size_t maximumResponseBytes,
        std::uint32_t expectedStatus,
        WindowsCommercialHTTPCompletion completion
    );

    void shutdown() noexcept;

private:
    [[nodiscard]] bool start(
        std::string method,
        std::string_view path,
        std::string bearer,
        std::string body,
        std::size_t maximumRequestBytes,
        std::size_t maximumResponseBytes,
        std::uint32_t expectedStatus,
        WindowsCommercialHTTPCompletion completion
    );

    std::string origin_;
    std::mutex mutex_;
    std::vector<std::thread> workers_;
    bool stopping_ = false;
};

}  // namespace superconnect
