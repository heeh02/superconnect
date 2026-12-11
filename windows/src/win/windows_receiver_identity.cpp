#include "win/windows_receiver_identity.hpp"

#ifdef _WIN32

#include <objbase.h>

#include <cstdint>
#include <iterator>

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
    if (!EnumDisplaySettingsW(nullptr, ENUM_CURRENT_SETTINGS, &mode)) return {};
    return {
        static_cast<int>(mode.dmPelsWidth),
        static_cast<int>(mode.dmPelsHeight),
        static_cast<int>(mode.dmDisplayFrequency > 1 ? mode.dmDisplayFrequency : 60),
        window == nullptr ? 1.0F : static_cast<float>(GetDpiForWindow(window)) / 96.0F,
    };
}

}  // namespace superconnect

#endif
