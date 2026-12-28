#pragma once

#ifdef _WIN32

#include <cstdint>
#include <filesystem>
#include <span>
#include <string_view>
#include <vector>

namespace superconnect {

class WindowsPeerSecretStore final {
public:
    enum class LoadState : std::uint8_t { missing, present, unavailable };
    struct LoadResult {
        LoadState state = LoadState::unavailable;
        std::vector<std::uint8_t> bytes;
    };

    explicit WindowsPeerSecretStore(std::filesystem::path relativeDirectory = {});

    [[nodiscard]] LoadResult load(std::string_view peerId) const;
    [[nodiscard]] bool store(std::string_view peerId, std::span<const std::uint8_t> secret) const;

    // Call only after this process has drained its authenticators and session writers.
    // Removes pairing records only; never recursively deletes the application directory.
    [[nodiscard]] bool forget_all() const noexcept;

private:
    [[nodiscard]] std::filesystem::path path_for(std::string_view peerId) const;

    std::filesystem::path root_;
    std::filesystem::path localAppData_;
};

}  // namespace superconnect

#endif
