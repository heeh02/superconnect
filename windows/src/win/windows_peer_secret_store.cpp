#include "win/windows_peer_secret_store.hpp"

#ifdef _WIN32

#include "superconnect_auth_v1.h"

#include <windows.h>

#include <shlobj.h>
#include <wincrypt.h>

#include <cctype>
#include <algorithm>
#include <fstream>
#include <memory>
#include <utility>

namespace superconnect {
namespace {

DATA_BLOB blob(std::span<const std::uint8_t> bytes) {
    return {
        static_cast<DWORD>(bytes.size()),
        const_cast<BYTE*>(reinterpret_cast<const BYTE*>(bytes.data())),
    };
}

struct ScopedBlob final {
    DATA_BLOB value{};
    ~ScopedBlob() {
        if (value.pbData) {
            SecureZeroMemory(value.pbData, value.cbData);
            LocalFree(value.pbData);
        }
    }
    ScopedBlob() = default;
    ScopedBlob(const ScopedBlob&) = delete;
    ScopedBlob& operator=(const ScopedBlob&) = delete;
};

bool replace_encrypted_file(const std::filesystem::path& path, const DATA_BLOB& data) {
    GUID id{};
    wchar_t suffix[40]{};
    if (FAILED(CoCreateGuid(&id)) || StringFromGUID2(id, suffix, 40) != 39) return false;
    const auto pending = path.parent_path() / (std::wstring(suffix) + L".tmp");
    const HANDLE file = CreateFileW(pending.c_str(), GENERIC_WRITE, 0, nullptr,
                                    CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    const bool saved = WriteFile(file, data.pbData, data.cbData, &written, nullptr)
        && written == data.cbData && FlushFileBuffers(file);
    const bool closed = CloseHandle(file) != FALSE;
    if (saved && closed && MoveFileExW(pending.c_str(), path.c_str(),
                                       MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH)) {
        return true;
    }
    DeleteFileW(pending.c_str());
    return false;
}

}  // namespace

WindowsPeerSecretStore::WindowsPeerSecretStore(std::filesystem::path relativeDirectory) {
    if (relativeDirectory.empty()) {
        relativeDirectory = std::filesystem::path(L"Superconnect") / L"Peers";
    }
    if (relativeDirectory.is_absolute() || relativeDirectory.has_root_path()) return;
    for (const auto& component : relativeDirectory) {
        if (component == L".." || component == L".") return;
    }
    PWSTR local = nullptr;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_LocalAppData, KF_FLAG_CREATE, nullptr, &local))) {
        const std::unique_ptr<wchar_t, decltype(&CoTaskMemFree)> owned(local, CoTaskMemFree);
        root_ = std::filesystem::path(owned.get()) / std::move(relativeDirectory);
    }
}

std::filesystem::path WindowsPeerSecretStore::path_for(std::string_view peerId) const {
    if (root_.empty() || peerId.empty()) return {};
    std::string safe;
    for (const unsigned char value : peerId) {
        if (std::isalnum(value) || value == '-' || value == '_' || value == '{' || value == '}') {
            safe.push_back(static_cast<char>(value));
        }
    }
    if (safe.empty()) safe = "unknown";
    return root_ / (safe + ".bin");
}

WindowsPeerSecretStore::LoadResult WindowsPeerSecretStore::load(std::string_view peerId) const {
    const auto path = path_for(peerId);
    if (path.empty()) return {};
    std::error_code error;
    if (!std::filesystem::exists(path, error)) {
        return {error ? LoadState::unavailable : LoadState::missing, {}};
    }
    if (error) return {};
    std::ifstream input(path, std::ios::binary | std::ios::ate);
    if (!input) return {};
    const auto count = input.tellg();
    if (count <= 0 || count > 64 * 1024) return {};
    std::vector<std::uint8_t> protectedBytes(static_cast<std::size_t>(count));
    input.seekg(0);
    if (!input.read(reinterpret_cast<char*>(protectedBytes.data()),
                    static_cast<std::streamsize>(protectedBytes.size()))) return {};
    const auto entropyBytes = std::vector<std::uint8_t>(peerId.begin(), peerId.end());
    DATA_BLOB source = blob(protectedBytes);
    DATA_BLOB entropy = blob(entropyBytes);
    ScopedBlob clear;
    const bool opened = CryptUnprotectData(&source, nullptr, &entropy, nullptr, nullptr,
                                            CRYPTPROTECT_UI_FORBIDDEN, &clear.value) != FALSE;
    SecureZeroMemory(protectedBytes.data(), protectedBytes.size());
    if (!opened || !clear.value.pbData || clear.value.cbData != SC_AUTH_PAIR_SECRET_BYTES) return {};
    return {LoadState::present, std::vector<std::uint8_t>(
        clear.value.pbData, clear.value.pbData + clear.value.cbData)};
}

bool WindowsPeerSecretStore::store(
    std::string_view peerId, std::span<const std::uint8_t> secret
) const {
    const auto path = path_for(peerId);
    if (path.empty() || secret.size() != SC_AUTH_PAIR_SECRET_BYTES) return false;
    std::error_code error;
    std::filesystem::create_directories(path.parent_path(), error);
    if (error) return false;
    const auto entropyBytes = std::vector<std::uint8_t>(peerId.begin(), peerId.end());
    DATA_BLOB source = blob(secret);
    DATA_BLOB entropy = blob(entropyBytes);
    ScopedBlob sealed;
    return CryptProtectData(&source, L"Superconnect peer secret", &entropy, nullptr, nullptr,
                            CRYPTPROTECT_UI_FORBIDDEN, &sealed.value)
        && sealed.value.pbData && sealed.value.cbData != 0
        && replace_encrypted_file(path, sealed.value);
}

}  // namespace superconnect

#endif
