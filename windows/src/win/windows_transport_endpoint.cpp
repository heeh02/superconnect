#include "win/windows_transport_endpoint.hpp"

#ifdef _WIN32

#include <winsock2.h>
#include <ws2tcpip.h>

#include <algorithm>
#include <array>
#include <cstdio>
#include <memory>
#include <string>

namespace superconnect {
namespace {

struct AddrInfoDeleter final {
    void operator()(addrinfo* addresses) const noexcept {
        if (addresses != nullptr) freeaddrinfo(addresses);
    }
};

bool numeric_endpoint(const sockaddr* address, ScTransportEndpointV1& output) noexcept {
    if (address == nullptr) return false;
    output = SC_TRANSPORT_ENDPOINT_V1_INIT;
    if (address->sa_family == AF_INET) {
        const auto* ipv4 = reinterpret_cast<const sockaddr_in*>(address);
        output.family = SC_TRANSPORT_FAMILY_IPV4;
        output.port = ntohs(ipv4->sin_port);
        const auto* bytes = reinterpret_cast<const std::uint8_t*>(&ipv4->sin_addr);
        std::copy_n(bytes, 4, output.address);
        return true;
    }
    if (address->sa_family == AF_INET6) {
        const auto* ipv6 = reinterpret_cast<const sockaddr_in6*>(address);
        output.family = SC_TRANSPORT_FAMILY_IPV6;
        output.port = ntohs(ipv6->sin6_port);
        output.scope_id = ipv6->sin6_scope_id;
        std::copy_n(
            reinterpret_cast<const std::uint8_t*>(&ipv6->sin6_addr),
            16,
            output.address
        );
        return true;
    }
    return false;
}

}  // namespace

std::vector<ScTransportEndpointV1> windows_resolve_transport_endpoints(
    std::string_view host,
    std::uint16_t port
) {
    std::vector<ScTransportEndpointV1> result;
    if (host.empty() || port == 0) return result;
    const std::string hostName(host);
    std::array<char, 6> service{};
    std::snprintf(service.data(), service.size(), "%u", static_cast<unsigned int>(port));
    addrinfo hints{};
    hints.ai_socktype = SOCK_STREAM;
    hints.ai_protocol = IPPROTO_TCP;
    hints.ai_family = AF_UNSPEC;
    addrinfo* rawAddresses = nullptr;
    if (getaddrinfo(hostName.c_str(), service.data(), &hints, &rawAddresses) != 0) {
        return result;
    }
    const std::unique_ptr<addrinfo, AddrInfoDeleter> addresses(rawAddresses);
    for (auto* current = rawAddresses; current != nullptr; current = current->ai_next) {
        ScTransportEndpointV1 numeric = SC_TRANSPORT_ENDPOINT_V1_INIT;
        if (numeric_endpoint(current->ai_addr, numeric)) result.push_back(numeric);
    }
    return result;
}

ScTransportEndpointV1 windows_transport_listener_endpoint(
    std::uint16_t port,
    bool loopbackOnly
) {
    ScTransportEndpointV1 endpoint = SC_TRANSPORT_ENDPOINT_V1_INIT;
    endpoint.port = port;
    if (loopbackOnly) {
        endpoint.family = SC_TRANSPORT_FAMILY_IPV4;
        endpoint.address[0] = 127;
        endpoint.address[3] = 1;
    } else {
        endpoint.family = SC_TRANSPORT_FAMILY_IPV6;
    }
    return endpoint;
}

}  // namespace superconnect

#endif
