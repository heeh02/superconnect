#pragma once

#ifdef _WIN32

#include <winsock2.h>
#include <ws2tcpip.h>

#include "win/windows_transport_endpoint.hpp"

namespace superconnect::detail {

/// The native async lookup contract. Controlled tests can complete a pending call without
/// contacting a name server or modifying the resolver settings of the host.
struct NameLookupApi final {
    decltype(&::GetAddrInfoExW) begin = ::GetAddrInfoExW;
    decltype(&::GetAddrInfoExCancel) cancel = ::GetAddrInfoExCancel;
    decltype(&::FreeAddrInfoExW) release = ::FreeAddrInfoExW;
};

[[nodiscard]] std::vector<ScTransportEndpointV1> resolve_source_name(
    std::string_view host,
    std::uint16_t port,
    std::stop_token stop,
    std::chrono::steady_clock::time_point deadline,
    NameLookupApi api
);

}  // namespace superconnect::detail

#endif
