#pragma once

#ifdef _WIN32

#include <windows.h>

#include <cstdint>
#include <string_view>

namespace superconnect {

class WindowsSingleInstance final {
public:
    enum class StartResult : std::uint8_t {
        primary,
        alreadyRunning,
        unavailable,
    };

    WindowsSingleInstance() = default;
    ~WindowsSingleInstance();

    WindowsSingleInstance(const WindowsSingleInstance&) = delete;
    WindowsSingleInstance& operator=(const WindowsSingleInstance&) = delete;

    [[nodiscard]] StartResult acquire(std::wstring_view mutexName);

private:
    HANDLE mutex_ = nullptr;
};

}  // namespace superconnect

#endif
