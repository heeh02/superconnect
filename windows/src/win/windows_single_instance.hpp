#pragma once

#ifdef _WIN32

#include <windows.h>

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect {

struct WindowsCommandLineArguments final {
    bool hasCheckoutCallback = false;
    std::wstring checkoutCallback;
};

/// Uses the Windows parser so a quoted protocol argument is treated as one exact URI argument.
[[nodiscard]] std::optional<WindowsCommandLineArguments>
windows_command_line_arguments();

class WindowsSingleInstance final {
public:
    enum class StartResult : std::uint8_t {
        primary,
        forwarded,
        alreadyRunning,
        unavailable,
    };

    WindowsSingleInstance() = default;
    ~WindowsSingleInstance();

    WindowsSingleInstance(const WindowsSingleInstance&) = delete;
    WindowsSingleInstance& operator=(const WindowsSingleInstance&) = delete;

    [[nodiscard]] StartResult acquire_or_forward(
        std::wstring_view windowClassName,
        std::wstring_view checkoutCallback,
        std::wstring_view mutexName
    );

private:
    HANDLE mutex_ = nullptr;
};

}  // namespace superconnect

#endif
