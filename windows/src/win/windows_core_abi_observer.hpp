#pragma once

#ifdef _WIN32

#include <optional>

namespace superconnect {

// nullopt preserves normal GUI startup; a value is the immediate process exit.
std::optional<int> observe_core_abi_if_requested_v1() noexcept;

}  // namespace superconnect

#endif
