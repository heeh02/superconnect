#pragma once

#ifdef _WIN32

#include "superconnect_transport.h"

#include <cstdint>
#include <string_view>
#include <vector>

namespace superconnect {

/// Resolve the user-entered Source host on Windows, then pass numeric endpoints to Rust.
[[nodiscard]] std::vector<ScTransportEndpointV1> windows_resolve_transport_endpoints(
    std::string_view host,
    std::uint16_t port
);

/// Build the product-selected numeric listener endpoint.
[[nodiscard]] ScTransportEndpointV1 windows_transport_listener_endpoint(
    std::uint16_t port,
    bool loopbackOnly
);

}  // namespace superconnect

#endif
