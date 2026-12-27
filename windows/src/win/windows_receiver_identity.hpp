#pragma once

#ifdef _WIN32

#include "core/receiver_session.hpp"

#include <string>
#include <string_view>
#include <windows.h>

namespace superconnect {

[[nodiscard]] std::wstring windows_wide(std::string_view value);
[[nodiscard]] std::string windows_device_name();
/// Local interface inventory only, requested explicitly from the Receive page.
[[nodiscard]] std::wstring windows_receiver_addresses(std::uint16_t port, bool loopbackOnly);
[[nodiscard]] std::string windows_stable_peer_id(
    std::wstring_view registryPath = L"Software\\Superconnect",
    std::wstring_view valueName = L"PeerId"
);
[[nodiscard]] ReceiverCaps windows_receiver_caps(HWND window);

}  // namespace superconnect

#endif
