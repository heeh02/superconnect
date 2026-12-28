#pragma once

#ifdef _WIN32
#include <winsock2.h>
#include <windows.h>
#include <windns.h>

#include <cstdint>
#include <string>
#include <vector>

namespace superconnect {

// Snapshot only addresses and interface indices. Adapter names and DNS-SD TXT
// records are not needed to populate the existing manual address field.
struct WindowsDiscoveryNetwork {
    std::vector<std::uint32_t> indices;
    std::vector<std::string> localAddresses;
    [[nodiscard]] static WindowsDiscoveryNetwork inspect();
    [[nodiscard]] std::vector<std::string> remote_addresses(
        const DNS_SERVICE_INSTANCE& instance) const;
};

struct WindowsDiscoveryApi {
    decltype(&DnsServiceBrowse) browse = DnsServiceBrowse;
    decltype(&DnsServiceBrowseCancel) cancelBrowse = DnsServiceBrowseCancel;
    decltype(&DnsServiceResolve) resolve = DnsServiceResolve;
    decltype(&DnsServiceResolveCancel) cancelResolve = DnsServiceResolveCancel;
    decltype(&WindowsDiscoveryNetwork::inspect) inspect = WindowsDiscoveryNetwork::inspect;
};

} // namespace superconnect
#endif
