#pragma once

#ifdef _WIN32

#include <cstdint>
#include <filesystem>
#include <optional>
#include <string>

namespace superconnect::windows_android_lab {

struct Options final {
    std::string host;
    std::uint16_t port = 0;
    std::filesystem::path presentedSignal;
    std::optional<std::uint32_t> realWgcMonitorIndex;
    bool testWindow = false;
    bool fullHd = false;
    bool fullRate = false;
    std::string encoder = "auto";
    std::optional<std::uint32_t> soakSeconds;
    std::filesystem::path stopFile;
};

int check_hardware_encoder();
int run(const Options& options);

}  // namespace superconnect::windows_android_lab

#endif
