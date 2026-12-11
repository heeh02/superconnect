#include "win/windows_source_endpoint_text.hpp"

#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#else
#include <arpa/inet.h>
#endif

#include <algorithm>
#include <charconv>
#include <cstddef>
#include <string>
#include <system_error>

namespace superconnect {
namespace {

constexpr std::size_t kMaximumHostCharacters = 255;
constexpr std::size_t kMaximumEndpointCharacters = 263;

bool valid_ipv4(std::string_view host) {
    in_addr address{};
    const std::string copy(host);
#ifdef _WIN32
    return InetPtonA(AF_INET, copy.c_str(), &address) == 1;
#else
    return inet_pton(AF_INET, copy.c_str(), &address) == 1;
#endif
}

bool valid_ipv6(std::string_view host) {
    in6_addr address{};
    const std::string copy(host);
#ifdef _WIN32
    return InetPtonA(AF_INET6, copy.c_str(), &address) == 1;
#else
    return inet_pton(AF_INET6, copy.c_str(), &address) == 1;
#endif
}

bool valid_dns_or_ipv4(std::string_view host) {
    if (host.empty() || host.size() > kMaximumHostCharacters
        || host.front() == '.' || host.back() == '.'
        || host.find("..") != std::string_view::npos) {
        return false;
    }
    const bool numericAddress = std::all_of(host.begin(), host.end(), [](unsigned char value) {
        return (value >= '0' && value <= '9') || value == '.';
    });
    if (numericAddress) return valid_ipv4(host);

    std::size_t labelStart = 0;
    while (labelStart < host.size()) {
        const auto dot = host.find('.', labelStart);
        const auto labelEnd = dot == std::string_view::npos ? host.size() : dot;
        const auto label = host.substr(labelStart, labelEnd - labelStart);
        if (label.empty() || label.size() > 63 || label.front() == '-' || label.back() == '-') {
            return false;
        }
        if (!std::all_of(label.begin(), label.end(), [](unsigned char value) {
                return (value >= 'a' && value <= 'z')
                    || (value >= 'A' && value <= 'Z')
                    || (value >= '0' && value <= '9') || value == '-';
            })) {
            return false;
        }
        if (dot == std::string_view::npos) break;
        labelStart = dot + 1;
    }
    return true;
}

std::optional<std::uint16_t> parse_port(std::string_view value) noexcept {
    if (value.empty() || value.size() > 5
        || !std::all_of(value.begin(), value.end(), [](unsigned char character) {
               return character >= '0' && character <= '9';
           })) {
        return std::nullopt;
    }
    unsigned int port = 0;
    const auto result = std::from_chars(value.data(), value.data() + value.size(), port);
    if (result.ec != std::errc{} || result.ptr != value.data() + value.size()
        || port == 0 || port > 65535) {
        return std::nullopt;
    }
    return static_cast<std::uint16_t>(port);
}

}  // namespace

std::optional<WindowsSourceEndpointText> parse_windows_source_endpoint_text(
    std::string_view value,
    std::uint16_t defaultPort
) {
    if (value.empty() || value.size() > kMaximumEndpointCharacters || defaultPort == 0
        || !std::all_of(value.begin(), value.end(), [](unsigned char character) {
               return character >= 0x21 && character <= 0x7e;
           })) {
        return std::nullopt;
    }

    std::string_view host;
    std::uint16_t port = defaultPort;
    if (value.front() == '[') {
        const auto close = value.find(']');
        if (close == std::string_view::npos || close <= 1) return std::nullopt;
        host = value.substr(1, close - 1);
        if (host.find(':') == std::string_view::npos || !valid_ipv6(host)) {
            return std::nullopt;
        }
        const auto suffix = value.substr(close + 1);
        if (!suffix.empty()) {
            if (suffix.front() != ':') return std::nullopt;
            const auto parsedPort = parse_port(suffix.substr(1));
            if (!parsedPort) return std::nullopt;
            port = *parsedPort;
        }
    } else {
        if (value.find('[') != std::string_view::npos
            || value.find(']') != std::string_view::npos) {
            return std::nullopt;
        }
        const auto firstColon = value.find(':');
        if (firstColon == std::string_view::npos) {
            host = value;
            if (!valid_dns_or_ipv4(host)) return std::nullopt;
        } else if (value.find(':', firstColon + 1) != std::string_view::npos) {
            host = value;
            if (!valid_ipv6(host)) return std::nullopt;
        } else {
            host = value.substr(0, firstColon);
            if (!valid_dns_or_ipv4(host)) return std::nullopt;
            const auto parsedPort = parse_port(value.substr(firstColon + 1));
            if (!parsedPort) return std::nullopt;
            port = *parsedPort;
        }
    }

    return WindowsSourceEndpointText{std::string(host), port};
}

}  // namespace superconnect
