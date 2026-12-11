#include "win/windows_commercial_http.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <climits>
#include <cwctype>
#include <limits>
#include <optional>
#include <string>
#include <utility>

#ifdef _WIN32
#include <windows.h>
#include <winhttp.h>
#endif

namespace superconnect {
namespace {

constexpr std::size_t kMaximumResponseBytes = 8'192;

bool valid_path(std::string_view path) noexcept {
    return path == "/v1/account/email/code"
        || path == "/v1/account/email/session"
        || path == "/v1/account/delete"
        || path == "/v1/store/verify"
        || path == "/v1/device/challenge"
        || path == "/v1/device/enroll"
        || path == "/v1/grants/refresh";
}

void wipe(std::string& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    }
    value.clear();
    value.shrink_to_fit();
}

#ifdef _WIN32

constexpr std::size_t kMaximumRequestBytes = 8'192;

class WinHTTPHandle final {
public:
    explicit WinHTTPHandle(HINTERNET value = nullptr) noexcept : value_(value) {}
    ~WinHTTPHandle() { if (value_) WinHttpCloseHandle(value_); }
    WinHTTPHandle(const WinHTTPHandle&) = delete;
    WinHTTPHandle& operator=(const WinHTTPHandle&) = delete;
    WinHTTPHandle(WinHTTPHandle&& other) noexcept : value_(other.value_) { other.value_ = nullptr; }
    WinHTTPHandle& operator=(WinHTTPHandle&& other) noexcept {
        if (this == &other) return *this;
        if (value_) WinHttpCloseHandle(value_);
        value_ = other.value_;
        other.value_ = nullptr;
        return *this;
    }
    [[nodiscard]] HINTERNET get() const noexcept { return value_; }
    [[nodiscard]] explicit operator bool() const noexcept { return value_ != nullptr; }

private:
    HINTERNET value_;
};

std::optional<std::wstring> utf8_to_wide(std::string_view value) {
    if (value.empty() || value.size() > static_cast<std::size_t>(INT_MAX)) return std::nullopt;
    const int count = MultiByteToWideChar(
        CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()), nullptr, 0);
    if (count <= 0) return std::nullopt;
    std::wstring result(static_cast<std::size_t>(count), L'\0');
    if (MultiByteToWideChar(
            CP_UTF8, MB_ERR_INVALID_CHARS, value.data(), static_cast<int>(value.size()),
            result.data(), count) != count) return std::nullopt;
    return result;
}

void wipe_wide(std::wstring& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile wchar_t*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = L'\0';
    }
    value.clear();
}

std::optional<std::wstring> content_type(HINTERNET request) {
    DWORD bytes = 0;
    WinHttpQueryHeaders(
        request, WINHTTP_QUERY_CONTENT_TYPE, WINHTTP_HEADER_NAME_BY_INDEX,
        nullptr, &bytes, WINHTTP_NO_HEADER_INDEX);
    if (GetLastError() != ERROR_INSUFFICIENT_BUFFER || bytes == 0) return std::nullopt;
    std::wstring value(bytes / sizeof(wchar_t), L'\0');
    if (!WinHttpQueryHeaders(
            request, WINHTTP_QUERY_CONTENT_TYPE, WINHTTP_HEADER_NAME_BY_INDEX,
            value.data(), &bytes, WINHTTP_NO_HEADER_INDEX)) return std::nullopt;
    if (!value.empty() && value.back() == L'\0') value.pop_back();
    return value;
}

bool content_type_is_json(std::wstring value) {
    const auto separator = value.find(L';');
    if (separator != std::wstring::npos) value.resize(separator);
    std::transform(value.begin(), value.end(), value.begin(), [](wchar_t character) {
        return static_cast<wchar_t>(towlower(character));
    });
    return value == L"application/json";
}

std::optional<std::uint32_t> response_status(HINTERNET request) {
    DWORD status = 0;
    DWORD bytes = sizeof(status);
    if (!WinHttpQueryHeaders(
            request, WINHTTP_QUERY_STATUS_CODE | WINHTTP_QUERY_FLAG_NUMBER,
            WINHTTP_HEADER_NAME_BY_INDEX, &status, &bytes, WINHTTP_NO_HEADER_INDEX)) {
        return std::nullopt;
    }
    return status;
}

struct ResponseContentLength final {
    bool present = false;
    std::uint32_t value = 0;
};

std::optional<ResponseContentLength> response_content_length(HINTERNET request) {
    DWORD length = 0;
    DWORD bytes = sizeof(length);
    if (!WinHttpQueryHeaders(
            request, WINHTTP_QUERY_CONTENT_LENGTH | WINHTTP_QUERY_FLAG_NUMBER,
            WINHTTP_HEADER_NAME_BY_INDEX, &length, &bytes, WINHTTP_NO_HEADER_INDEX)) {
        if (GetLastError() == ERROR_WINHTTP_HEADER_NOT_FOUND) {
            return ResponseContentLength{};
        }
        return std::nullopt;
    }
    return ResponseContentLength{true, length};
}

WindowsCommercialHTTPResult perform_request(
    const std::string& origin,
    const std::string& method,
    std::string_view path,
    std::string_view bearer,
    std::string_view body,
    std::size_t maximumRequestBytes,
    std::size_t maximumResponseBytes,
    std::uint32_t expectedStatus
) {
    WindowsCommercialHTTPResult result;
    if (!valid_path(path) || maximumRequestBytes > kMaximumRequestBytes
        || maximumResponseBytes == 0 || maximumResponseBytes > kMaximumResponseBytes
        || body.size() > maximumRequestBytes) return result;
    const auto originWide = utf8_to_wide(origin);
    const auto pathWide = utf8_to_wide(path);
    const auto methodWide = utf8_to_wide(method);
    if (!originWide || !pathWide || !methodWide) return result;

    std::array<wchar_t, 16> schemeBuffer{};
    std::array<wchar_t, 512> hostBuffer{};
    std::array<wchar_t, 4> pathBuffer{};
    std::array<wchar_t, 4> extraInfoBuffer{};
    URL_COMPONENTS components{};
    components.dwStructSize = sizeof(components);
    components.lpszScheme = schemeBuffer.data();
    components.dwSchemeLength = static_cast<DWORD>(schemeBuffer.size());
    components.lpszHostName = hostBuffer.data();
    components.dwHostNameLength = static_cast<DWORD>(hostBuffer.size());
    components.lpszUrlPath = pathBuffer.data();
    components.dwUrlPathLength = static_cast<DWORD>(pathBuffer.size());
    components.lpszExtraInfo = extraInfoBuffer.data();
    components.dwExtraInfoLength = static_cast<DWORD>(extraInfoBuffer.size());
    if (!WinHttpCrackUrl(
            originWide->c_str(), static_cast<DWORD>(originWide->size()), 0, &components)
        || components.nScheme != INTERNET_SCHEME_HTTPS || components.dwHostNameLength == 0
        || components.dwUrlPathLength != 0 || components.dwExtraInfoLength != 0) return result;

    WinHTTPHandle session(WinHttpOpen(
        L"Superconnect/1.0", WINHTTP_ACCESS_TYPE_AUTOMATIC_PROXY,
        WINHTTP_NO_PROXY_NAME, WINHTTP_NO_PROXY_BYPASS, 0));
    if (!session) return result;
    DWORD disableCookies = WINHTTP_DISABLE_COOKIES;
    if (!WinHttpSetOption(
            session.get(), WINHTTP_OPTION_DISABLE_FEATURE,
            &disableCookies, sizeof(disableCookies))) return result;
    if (!WinHttpSetTimeouts(session.get(), 5'000, 10'000, 5'000, 15'000)) return result;

    WinHTTPHandle connection(WinHttpConnect(
        session.get(), components.lpszHostName, components.nPort, 0));
    if (!connection) return result;
    WinHTTPHandle request(WinHttpOpenRequest(
        connection.get(), methodWide->c_str(), pathWide->c_str(), nullptr,
        WINHTTP_NO_REFERER, WINHTTP_DEFAULT_ACCEPT_TYPES, WINHTTP_FLAG_SECURE));
    if (!request) return result;

    DWORD redirectPolicy = WINHTTP_OPTION_REDIRECT_POLICY_NEVER;
    if (!WinHttpSetOption(
            request.get(), WINHTTP_OPTION_REDIRECT_POLICY,
            &redirectPolicy, sizeof(redirectPolicy))) return result;
    const wchar_t* headers =
        L"Accept: application/json\r\nContent-Type: application/json\r\nCache-Control: no-store\r\n";
    if (!WinHttpAddRequestHeaders(request.get(), headers, -1L, WINHTTP_ADDREQ_FLAG_ADD)) {
        return result;
    }
    if (!bearer.empty()) {
        auto authorizationHeader = windows_commercial_authorization_header(bearer);
        auto authorization = utf8_to_wide(authorizationHeader);
        wipe(authorizationHeader);
        if (!authorization) return result;
        const bool added = WinHttpAddRequestHeaders(
            request.get(), authorization->c_str(), -1L, WINHTTP_ADDREQ_FLAG_ADD);
        wipe_wide(*authorization);
        if (!added) return result;
    }
    const auto* data = body.empty()
        ? WINHTTP_NO_REQUEST_DATA
        : reinterpret_cast<const void*>(body.data());
    if (!WinHttpSendRequest(
            request.get(), WINHTTP_NO_ADDITIONAL_HEADERS, 0,
            const_cast<void*>(data), static_cast<DWORD>(body.size()),
            static_cast<DWORD>(body.size()), 0)
        || !WinHttpReceiveResponse(request.get(), nullptr)) return result;
    const auto status = response_status(request.get());
    if (!status || *status != expectedStatus) return result;
    if (expectedStatus == 204U) {
        const auto length = response_content_length(request.get());
        DWORD available = 0;
        if (!length || !WinHttpQueryDataAvailable(request.get(), &available)) {
            return result;
        }
        const auto declaredLength = length->present
            ? std::optional<std::uint32_t>(length->value) : std::nullopt;
        if (!windows_commercial_empty_204_response(
                *status, declaredLength, available)) {
            return result;
        }
        result.success = true;
        result.status = *status;
        return result;
    }
    const auto length = response_content_length(request.get());
    if (!length || length->value > maximumResponseBytes) return result;
    const auto type = content_type(request.get());
    if (!type || !content_type_is_json(*type)) return result;

    std::string response;
    response.reserve(std::min<std::size_t>(length->value, maximumResponseBytes));
    std::array<char, 4'096> buffer{};
    while (true) {
        DWORD available = 0;
        if (!WinHttpQueryDataAvailable(request.get(), &available)) return result;
        if (available == 0) break;
        if (available > maximumResponseBytes - response.size()) return result;
        const auto oldSize = response.size();
        response.resize(oldSize + available);
        DWORD read = 0;
        while (read < available) {
            const DWORD requestBytes = std::min<DWORD>(
                available - read, static_cast<DWORD>(buffer.size()));
            DWORD count = 0;
            if (!WinHttpReadData(
                    request.get(), buffer.data(), requestBytes, &count) || count == 0) {
                return result;
            }
            std::copy_n(buffer.data(), count, response.data() + oldSize + read);
            read += count;
        }
    }
    if (response.empty() || response.size() > maximumResponseBytes) return result;
    result.success = true;
    result.status = *status;
    result.body = std::move(response);
    return result;
}

#endif

}  // namespace

std::string windows_commercial_authorization_header(std::string_view accountBearer) {
    constexpr std::string_view prefix = "Bearer ";
    if (accountBearer.size() <= prefix.size()
        || accountBearer.substr(0, prefix.size()) != prefix
        || accountBearer.substr(prefix.size()).starts_with(prefix)
        || accountBearer.find_first_of("\r\n") != std::string_view::npos) return {};
    return std::string("Authorization: ") + std::string(accountBearer) + "\r\n";
}

bool windows_commercial_empty_204_response(
    std::uint32_t status,
    std::optional<std::uint32_t> contentLength,
    std::uint32_t availableBytes
) noexcept {
    return status == 204U
        && (!contentLength || *contentLength == 0U)
        && availableBytes == 0U;
}

WindowsCommercialHTTP::WindowsCommercialHTTP(std::string origin)
    : origin_(std::move(origin)) {}

WindowsCommercialHTTP::~WindowsCommercialHTTP() {
    shutdown();
}

bool WindowsCommercialHTTP::start_post(
    std::string_view path,
    std::string bearer,
    std::string body,
    std::size_t maximumRequestBytes,
    std::size_t maximumResponseBytes,
    std::uint32_t expectedStatus,
    WindowsCommercialHTTPCompletion completion
) {
    return start(
        "POST", path, std::move(bearer), std::move(body), maximumRequestBytes,
        maximumResponseBytes, expectedStatus, std::move(completion));
}

bool WindowsCommercialHTTP::start(
    std::string method,
    std::string_view path,
    std::string bearer,
    std::string body,
    std::size_t maximumRequestBytes,
    std::size_t maximumResponseBytes,
    std::uint32_t expectedStatus,
    WindowsCommercialHTTPCompletion completion
) {
    if (!completion || !valid_path(path) || body.size() > maximumRequestBytes
        || maximumResponseBytes == 0 || maximumResponseBytes > kMaximumResponseBytes) {
        wipe(bearer);
        wipe(body);
        return false;
    }
#ifdef _WIN32
    std::string pathCopy(path);
    std::scoped_lock lock(mutex_);
    if (stopping_) {
        wipe(bearer);
        wipe(body);
        return false;
    }
    workers_.emplace_back([
        origin = origin_, method = std::move(method), path = std::move(pathCopy),
        bearer = std::move(bearer), body = std::move(body), maximumRequestBytes,
        maximumResponseBytes, expectedStatus, completion = std::move(completion)
    ]() mutable {
        auto result = perform_request(
            origin, method, path, bearer, body, maximumRequestBytes,
            maximumResponseBytes, expectedStatus);
        wipe(bearer);
        wipe(body);
        try { completion(std::move(result)); } catch (...) {}
    });
    return true;
#else
    static_cast<void>(method);
    static_cast<void>(path);
    static_cast<void>(maximumRequestBytes);
    static_cast<void>(maximumResponseBytes);
    static_cast<void>(expectedStatus);
    wipe(bearer);
    wipe(body);
    return false;
#endif
}

void WindowsCommercialHTTP::shutdown() noexcept {
#ifdef _WIN32
    std::vector<std::thread> workers;
    {
        std::scoped_lock lock(mutex_);
        stopping_ = true;
        workers.swap(workers_);
    }
    for (auto& worker : workers) {
        if (worker.joinable()) worker.join();
    }
#else
    std::scoped_lock lock(mutex_);
    stopping_ = true;
#endif
}

}  // namespace superconnect
