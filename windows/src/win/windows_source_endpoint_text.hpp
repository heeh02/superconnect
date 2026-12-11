#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect {

struct WindowsSourceEndpointText final {
    std::string host;
    std::uint16_t port = 0;
};

/// Parses the user-entered host or host:port form used by the Windows Source view.
/// IPv6 may be bare for the default port; use brackets when adding an explicit port.
[[nodiscard]] std::optional<WindowsSourceEndpointText> parse_windows_source_endpoint_text(
    std::string_view value,
    std::uint16_t defaultPort = 8888
);

}  // namespace superconnect
