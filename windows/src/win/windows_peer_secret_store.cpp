#include "win/windows_peer_secret_store.hpp"

#ifdef _WIN32

#include <windows.h>

#include <shlobj.h>
#include <wincrypt.h>

#include <cctype>
#include <algorithm>
#include <fstream>
#include <iterator>
#include <utility>

namespace superconnect {
namespace {

DATA_BLOB blob(std::span<const std::uint8_t> bytes) {
    return {
        static_cast<DWORD>(bytes.size()),
        const_cast<BYTE*>(reinterpret_cast<const BYTE*>(bytes.data())),
    };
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
        root_ = std::filesystem::path(local) / std::move(relativeDirectory);
        CoTaskMemFree(local);
    }
}

std::filesystem::path WindowsPeerSecretStore::path_for(std::string_view peerId) const {
    if (root_.empty()) return {};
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
    std::ifstream input(path, std::ios::binary);
    if (!input) return {};
    std::vector<std::uint8_t> protectedBytes{
        std::istreambuf_iterator<char>(input), std::istreambuf_iterator<char>()};
    if (protectedBytes.empty()) return {};
    const auto entropyBytes = std::vector<std::uint8_t>(peerId.begin(), peerId.end());
    DATA_BLOB source = blob(protectedBytes);
    DATA_BLOB entropy = blob(entropyBytes);
    DATA_BLOB clear{};
    if (!CryptUnprotectData(&source, nullptr, &entropy, nullptr, nullptr,
                            CRYPTPROTECT_UI_FORBIDDEN, &clear)) {
        SecureZeroMemory(protectedBytes.data(), protectedBytes.size());
        return {};
    }
    LoadResult result{LoadState::present,
                      std::vector<std::uint8_t>(clear.pbData, clear.pbData + clear.cbData)};
    if (clear.pbData != nullptr) {
        SecureZeroMemory(clear.pbData, clear.cbData);
        LocalFree(clear.pbData);
    }
    SecureZeroMemory(protectedBytes.data(), protectedBytes.size());
    return result;
}

bool WindowsPeerSecretStore::store(
    std::string_view peerId, std::span<const std::uint8_t> secret
) const {
    const auto path = path_for(peerId);
    if (path.empty() || secret.empty()) return false;
    const auto entropyBytes = std::vector<std::uint8_t>(peerId.begin(), peerId.end());
    DATA_BLOB source = blob(secret);
    DATA_BLOB entropy = blob(entropyBytes);
    DATA_BLOB protectedData{};
    if (!CryptProtectData(&source, L"Superconnect peer secret", &entropy, nullptr, nullptr,
                          CRYPTPROTECT_UI_FORBIDDEN, &protectedData)) {
        return false;
    }
    std::error_code error;
    std::filesystem::create_directories(path.parent_path(), error);
    if (error) {
        if (protectedData.pbData != nullptr) {
            SecureZeroMemory(protectedData.pbData, protectedData.cbData);
            LocalFree(protectedData.pbData);
        }
        return false;
    }
    std::ofstream output(path, std::ios::binary | std::ios::trunc);
    if (output) {
        output.write(reinterpret_cast<const char*>(protectedData.pbData), protectedData.cbData);
    }
    const bool success = output.good();
    if (protectedData.pbData != nullptr) {
        SecureZeroMemory(protectedData.pbData, protectedData.cbData);
        LocalFree(protectedData.pbData);
    }
    return success;
}

}  // namespace superconnect

#endif
