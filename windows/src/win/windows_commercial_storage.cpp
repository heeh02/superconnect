#include "win/windows_commercial_storage.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <string>
#include <utility>

#ifdef _WIN32
#include <shlobj.h>
#include <windows.h>
#include <wincrypt.h>
#endif

namespace superconnect {

#ifdef _WIN32
namespace {

DATA_BLOB data_blob(std::span<const std::uint8_t> bytes) {
    return {
        static_cast<DWORD>(bytes.size()),
        const_cast<BYTE*>(reinterpret_cast<const BYTE*>(bytes.data())),
    };
}

}  // namespace
#endif

void windows_commercial_wipe(std::span<std::uint8_t> bytes) noexcept {
#ifdef _WIN32
    if (!bytes.empty()) SecureZeroMemory(bytes.data(), bytes.size());
#else
    std::fill(bytes.begin(), bytes.end(), 0);
#endif
}

std::optional<std::filesystem::path> windows_commercial_local_app_data() {
#ifdef _WIN32
    PWSTR value = nullptr;
    if (FAILED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_CREATE, nullptr, &value))) {
        return std::nullopt;
    }
    std::filesystem::path result(value);
    CoTaskMemFree(value);
    return result;
#else
    return std::nullopt;
#endif
}

std::optional<WindowsProtectedBytes> windows_commercial_protect(
    std::span<const std::uint8_t> clear,
    std::string_view entropy,
    std::size_t maximumBytes
) {
#ifdef _WIN32
    if (clear.empty() || clear.size() > maximumBytes || entropy.empty()
        || entropy.size() > 256 || clear.size() > MAXDWORD) return std::nullopt;
    const auto entropyBytes = std::span<const std::uint8_t>(
        reinterpret_cast<const std::uint8_t*>(entropy.data()), entropy.size());
    DATA_BLOB source = data_blob(clear);
    DATA_BLOB entropyBlob = data_blob(entropyBytes);
    DATA_BLOB protectedData{};
    if (!CryptProtectData(
            &source, L"Superconnect protected commercial data", &entropyBlob,
            nullptr, nullptr, CRYPTPROTECT_UI_FORBIDDEN, &protectedData)) return std::nullopt;
    WindowsProtectedBytes result(protectedData.pbData,
                                 protectedData.pbData + protectedData.cbData);
    if (protectedData.pbData) {
        SecureZeroMemory(protectedData.pbData, protectedData.cbData);
        LocalFree(protectedData.pbData);
    }
    return result;
#else
    static_cast<void>(clear);
    static_cast<void>(entropy);
    static_cast<void>(maximumBytes);
    return std::nullopt;
#endif
}

std::optional<WindowsProtectedBytes> windows_commercial_unprotect(
    std::span<const std::uint8_t> protectedBytes,
    std::string_view entropy,
    std::size_t maximumBytes
) {
#ifdef _WIN32
    if (protectedBytes.empty() || protectedBytes.size() > maximumBytes * 2U
        || entropy.empty() || entropy.size() > 256 || protectedBytes.size() > MAXDWORD) {
        return std::nullopt;
    }
    const auto entropyBytes = std::span<const std::uint8_t>(
        reinterpret_cast<const std::uint8_t*>(entropy.data()), entropy.size());
    DATA_BLOB source = data_blob(protectedBytes);
    DATA_BLOB entropyBlob = data_blob(entropyBytes);
    DATA_BLOB clear{};
    if (!CryptUnprotectData(
            &source, nullptr, &entropyBlob, nullptr, nullptr,
            CRYPTPROTECT_UI_FORBIDDEN, &clear)) return std::nullopt;
    if (clear.cbData == 0 || clear.cbData > maximumBytes) {
        if (clear.pbData) LocalFree(clear.pbData);
        return std::nullopt;
    }
    WindowsProtectedBytes result(clear.pbData, clear.pbData + clear.cbData);
    if (clear.pbData) {
        SecureZeroMemory(clear.pbData, clear.cbData);
        LocalFree(clear.pbData);
    }
    return result;
#else
    static_cast<void>(protectedBytes);
    static_cast<void>(entropy);
    static_cast<void>(maximumBytes);
    return std::nullopt;
#endif
}

std::optional<WindowsProtectedBytes> windows_commercial_read_file(
    const std::filesystem::path& path,
    std::size_t maximumBytes
) {
    std::ifstream input(path, std::ios::binary);
    if (!input) return std::nullopt;
    WindowsProtectedBytes result{
        std::istreambuf_iterator<char>(input),
        std::istreambuf_iterator<char>(),
    };
    if (result.empty() || result.size() > maximumBytes) {
        windows_commercial_wipe(result);
        return std::nullopt;
    }
    return result;
}

bool windows_commercial_write_file_atomically(
    const std::filesystem::path& path,
    std::span<const std::uint8_t> bytes
) {
#ifdef _WIN32
    if (bytes.empty()) return false;
    std::error_code error;
    std::filesystem::create_directories(path.parent_path(), error);
    if (error) return false;
    const auto temporary = path.wstring() + L".tmp." + std::to_wstring(GetCurrentProcessId());
    const std::filesystem::path temporaryPath(temporary);
    {
        std::ofstream output(temporaryPath, std::ios::binary | std::ios::trunc);
        if (!output) return false;
        output.write(reinterpret_cast<const char*>(bytes.data()),
                     static_cast<std::streamsize>(bytes.size()));
        if (!output.good()) {
            output.close();
            std::filesystem::remove(temporaryPath, error);
            return false;
        }
    }
    if (!MoveFileExW(
            temporaryPath.c_str(), path.c_str(),
            MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        std::filesystem::remove(temporaryPath, error);
        return false;
    }
    return true;
#else
    static_cast<void>(path);
    static_cast<void>(bytes);
    return false;
#endif
}

}  // namespace superconnect
