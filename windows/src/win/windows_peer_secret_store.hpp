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

private:
    [[nodiscard]] std::filesystem::path path_for(std::string_view peerId) const;

    std::filesystem::path root_;
};

}  // namespace superconnect

#endif
