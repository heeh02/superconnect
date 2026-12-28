#include "win/windows_discovery_network.hpp"

#ifdef _WIN32
#include <ws2tcpip.h>
#include <iphlpapi.h>

#include <algorithm>
#include <array>
#include <utility>

namespace superconnect {
namespace {
std::string numeric(int family, const void* address) {
    std::array<char, INET6_ADDRSTRLEN> buffer{};
    if (!address || !InetNtopA(family, address, buffer.data(), buffer.size())) return {};
    return buffer.data();
}
} // namespace

WindowsDiscoveryNetwork WindowsDiscoveryNetwork::inspect() {
    constexpr ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST
        | GAA_FLAG_SKIP_DNS_SERVER | GAA_FLAG_SKIP_FRIENDLY_NAME;
    ULONG bytes = 16 * 1024;
    std::vector<unsigned char> storage;
    ULONG status = ERROR_BUFFER_OVERFLOW;
    for (int attempt = 0; attempt < 3 && status == ERROR_BUFFER_OVERFLOW; ++attempt) {
        if (bytes == 0 || bytes > 1024 * 1024) return {};
        storage.resize(bytes);
        status = GetAdaptersAddresses(AF_UNSPEC, flags, nullptr,
            reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data()), &bytes);
    }
    if (status != ERROR_SUCCESS) return {};
    WindowsDiscoveryNetwork result;
    for (auto* adapter = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data());
         adapter; adapter = adapter->Next) {
        for (auto* item = adapter->FirstUnicastAddress; item; item = item->Next) {
            const auto* address = item->Address.lpSockaddr;
            if (!address) continue;
            std::string host;
            if (address->sa_family == AF_INET)
                host = numeric(AF_INET, &reinterpret_cast<const sockaddr_in*>(address)->sin_addr);
            else if (address->sa_family == AF_INET6)
                host = numeric(AF_INET6, &reinterpret_cast<const sockaddr_in6*>(address)->sin6_addr);
            else continue;
            if (host.empty()) return {};
            result.localAddresses.push_back(std::move(host));
        }
        if (adapter->OperStatus != IfOperStatusUp || (adapter->Flags & IP_ADAPTER_NO_MULTICAST)
            || (adapter->IfType != IF_TYPE_ETHERNET_CSMACD && adapter->IfType != IF_TYPE_IEEE80211))
            continue;
        for (const auto index : {adapter->IfIndex, adapter->Ipv6IfIndex}) {
            if (index && result.indices.size() < 8
                && std::find(result.indices.begin(), result.indices.end(), index) == result.indices.end())
                result.indices.push_back(index);
        }
    }
    if (result.localAddresses.empty()) return {};
    return result;
}

std::vector<std::string> WindowsDiscoveryNetwork::remote_addresses(
    const DNS_SERVICE_INSTANCE& instance) const {
    std::vector<std::string> hosts;
    const auto add = [&](int family, const void* value) {
        auto host = numeric(family, value);
        if (!host.empty() && std::find(localAddresses.begin(), localAddresses.end(), host)
            == localAddresses.end()) hosts.push_back(std::move(host));
    };
    if (instance.ip4Address) {
        const auto first = *reinterpret_cast<const unsigned char*>(instance.ip4Address);
        if (first && first != 127 && first < 224) add(AF_INET, instance.ip4Address);
    }
    if (instance.ip6Address) {
        // The manual endpoint parser has no zone-id syntax. Never strip a
        // link-local scope or accept mapped IPv4 in place of a checked address.
        const auto first = *reinterpret_cast<const unsigned char*>(instance.ip6Address);
        if ((first & 0xe0) == 0x20 || (first & 0xfe) == 0xfc) add(AF_INET6, instance.ip6Address);
    }
    return hosts;
}

} // namespace superconnect
#endif
