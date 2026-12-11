#pragma once

#include <algorithm>
#include <span>
#include <string_view>

namespace superconnect {

inline constexpr std::wstring_view kCoreAbiObserverCommandV1 =
    L"--superconnect-core-abi-observe-v1";

enum class CoreAbiObserverCommandKind {
    normal,
    observe,
    malformed,
};

struct CoreAbiObserverCommand {
    CoreAbiObserverCommandKind kind = CoreAbiObserverCommandKind::normal;
    std::wstring_view output;
};

inline CoreAbiObserverCommand parse_core_abi_observer_command(
    std::span<const std::wstring_view> arguments
) noexcept {
    const auto hiddenPrefix = [](std::wstring_view argument) {
        return argument.starts_with(kCoreAbiObserverCommandV1);
    };
    const bool containsHiddenPrefix = std::any_of(
        arguments.begin(), arguments.end(), hiddenPrefix
    );
    if (!containsHiddenPrefix) return {};
    if (arguments.size() == 2
        && arguments[0] == kCoreAbiObserverCommandV1
        && !arguments[1].empty()
        && !hiddenPrefix(arguments[1])) {
        return {CoreAbiObserverCommandKind::observe, arguments[1]};
    }
    return {CoreAbiObserverCommandKind::malformed, {}};
}

}  // namespace superconnect
