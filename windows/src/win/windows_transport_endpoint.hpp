#pragma once

#ifdef _WIN32

#include "superconnect_transport.h"

#include <chrono>
#include <cstdint>
#include <stop_token>
#include <string_view>
#include <vector>

namespace superconnect {

/// Resolve the user-entered Source host within the connector's shared stop and deadline.
[[nodiscard]] std::vector<ScTransportEndpointV1> windows_resolve_transport_endpoints(
    std::string_view host,
    std::uint16_t port,
    std::stop_token stop,
    std::chrono::steady_clock::time_point deadline
);

/// Build the product-selected numeric listener endpoint.
[[nodiscard]] ScTransportEndpointV1 windows_transport_listener_endpoint(
    std::uint16_t port,
    bool loopbackOnly
);

}  // namespace superconnect

#endif
