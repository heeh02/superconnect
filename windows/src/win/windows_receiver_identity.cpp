#ifdef _WIN32
#include <winsock2.h>
#include <ws2tcpip.h>
#include <iphlpapi.h>
#endif
#include "win/windows_receiver_identity.hpp"

#ifdef _WIN32

#include <objbase.h>

#include <cstdint>
#include <iterator>
#include <vector>

namespace superconnect {
namespace {

std::string utf8(std::wstring_view value) {
    if (value.empty()) return {};
    const int size = WideCharToMultiByte(
        CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0, nullptr, nullptr
    );
    if (size <= 0) return {};
    std::string result(static_cast<std::size_t>(size), '\0');
    WideCharToMultiByte(
        CP_UTF8, 0, value.data(), static_cast<int>(value.size()),
        result.data(), size, nullptr, nullptr
    );
    return result;
}

}  // namespace

std::wstring windows_wide(std::string_view value) {
    if (value.empty()) return {};
    const int size = MultiByteToWideChar(
        CP_UTF8, 0, value.data(), static_cast<int>(value.size()), nullptr, 0
    );
    if (size <= 0) return {};
    std::wstring result(static_cast<std::size_t>(size), L'\0');
    MultiByteToWideChar(
        CP_UTF8, 0, value.data(), static_cast<int>(value.size()), result.data(), size
    );
    return result;
}

std::string windows_device_name() {
    wchar_t buffer[MAX_COMPUTERNAME_LENGTH + 1]{};
    DWORD length = static_cast<DWORD>(std::size(buffer));
    if (GetComputerNameW(buffer, &length)) return utf8(std::wstring_view(buffer, length));
    return "Windows PC";
}

std::wstring windows_receiver_addresses(std::uint16_t port, bool loopbackOnly) {
    if (!port) return {};
    const auto suffix = L":" + std::to_wstring(port);
    if (loopbackOnly) return L"127.0.0.1" + suffix;

    // Read the OS adapter table on demand. No network probes or DNS queries.
    ULONG size = 15 * 1024;
    constexpr ULONG flags = GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST
        | GAA_FLAG_SKIP_DNS_SERVER | GAA_FLAG_SKIP_FRIENDLY_NAME | GAA_FLAG_INCLUDE_GATEWAYS;
    std::vector<unsigned char> storage;
    for (unsigned attempt = 0; attempt < 3 && size <= 1024 * 1024; ++attempt) {
        storage.resize(size);
        auto* adapters = reinterpret_cast<IP_ADAPTER_ADDRESSES*>(storage.data());
        const auto result = GetAdaptersAddresses(AF_INET, flags, nullptr, adapters, &size);
        if (result == ERROR_BUFFER_OVERFLOW) continue;
        if (result != NO_ERROR) break;
        std::wstring addresses;
        unsigned count = 0;
        // Prefer active Ethernet/Wi-Fi routes. Skip local-only virtual adapters
        // without an IPv4 gateway rather than advertising them as reachable.
        for (auto* item = adapters; item && count < 3; item = item->Next) {
            if (item->OperStatus != IfOperStatusUp || !item->FirstGatewayAddress
                || (item->IfType != IF_TYPE_ETHERNET_CSMACD && item->IfType != IF_TYPE_IEEE80211)) continue;
            for (auto* ip = item->FirstUnicastAddress; ip && count < 3; ip = ip->Next) {
                const auto* address = ip->Address.lpSockaddr;
                if (!address || address->sa_family != AF_INET || ip->DadState != IpDadStatePreferred)
                    continue;
                const auto& entry = reinterpret_cast<const sockaddr_in*>(address)->sin_addr;
                const auto host = ntohl(entry.s_addr);
                if (host == 0 || (host >> 24) == 127 || (host >> 16) == 0xa9fe) continue;
                wchar_t value[INET_ADDRSTRLEN]{};
                if (!InetNtopW(AF_INET, &entry, value, std::size(value))) continue;
                if (count++) addresses += L"\r\n";
                addresses += value + suffix;
            }
        }
        return addresses;
    }
    return {};
}

std::string windows_stable_peer_id(
    std::wstring_view registryPath,
    std::wstring_view valueName
) {
    const auto newId = [] {
        GUID guid{};
        wchar_t text[64]{};
        if (SUCCEEDED(CoCreateGuid(&guid))
            && StringFromGUID2(guid, text, static_cast<int>(std::size(text))) > 0) {
            return utf8(text);
        }
        return std::string("windows-") + std::to_string(GetTickCount64());
    };

    if (registryPath.empty() || valueName.empty()
        || registryPath.size() > 512 || valueName.size() > 128
        || registryPath.find(L"..") != std::wstring_view::npos
        || registryPath.front() == L'\\' || registryPath.back() == L'\\') {
        return newId();
    }
    const std::wstring path(registryPath);
    const std::wstring name(valueName);

    HKEY key = nullptr;
    if (RegCreateKeyExW(HKEY_CURRENT_USER, path.c_str(), 0, nullptr, 0, KEY_READ | KEY_WRITE,
                        nullptr, &key, nullptr) != ERROR_SUCCESS) {
        return newId();
    }
    wchar_t value[64]{};
    DWORD type = 0;
    DWORD bytes = sizeof(value);
    if (RegQueryValueExW(key, name.c_str(), nullptr, &type,
                        reinterpret_cast<BYTE*>(value), &bytes)
            == ERROR_SUCCESS
        && type == REG_SZ && value[0] != L'\0') {
        value[std::size(value) - 1] = L'\0';
        RegCloseKey(key);
        return utf8(value);
    }

    const std::string peerId = newId();
    const std::wstring guidText = windows_wide(peerId);
    if (!guidText.empty()) {
        const DWORD valueBytes = static_cast<DWORD>((guidText.size() + 1) * sizeof(wchar_t));
        RegSetValueExW(key, name.c_str(), 0, REG_SZ,
                       reinterpret_cast<const BYTE*>(guidText.c_str()), valueBytes);
    }
    RegCloseKey(key);
    return peerId;
}

ReceiverCaps windows_receiver_caps(HWND window) {
    DEVMODEW mode{};
    mode.dmSize = sizeof(mode);
    MONITORINFOEXW monitor{};
    monitor.cbSize = sizeof(monitor);
    const auto device = window && GetMonitorInfoW(
        MonitorFromWindow(window, MONITOR_DEFAULTTONEAREST), &monitor)
        ? monitor.szDevice : nullptr;
    if (!EnumDisplaySettingsW(device, ENUM_CURRENT_SETTINGS, &mode)) return {};
    return {
        static_cast<int>(mode.dmPelsWidth),
        static_cast<int>(mode.dmPelsHeight),
        static_cast<int>(mode.dmDisplayFrequency > 1 ? mode.dmDisplayFrequency : 60),
        window == nullptr ? 1.0F : static_cast<float>(GetDpiForWindow(window)) / 96.0F,
    };
}

}  // namespace superconnect

#endif
