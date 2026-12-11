#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"

#include <memory>

namespace superconnect {

/// Constructs the selected Windows product target's native Source composition. Standard consumes
/// the verified all-device fact; the private G1 target consumes only its compile-time admission.
[[nodiscard]] std::unique_ptr<WindowsSourceRuntime> make_windows_source_product_runtime(
    WindowsSourceRuntimeCallbacks callbacks
);

}  // namespace superconnect

#endif
