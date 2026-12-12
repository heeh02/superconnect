#pragma once

#ifdef _WIN32

#include "win/windows_source_runtime.hpp"

#include <memory>

namespace superconnect {

/// Validate the selected executable profile and peer namespace before opening Source.
[[nodiscard]] std::unique_ptr<WindowsSourceRuntime> make_windows_source_product_runtime(
    WindowsSourceRuntimeCallbacks callbacks
);

}  // namespace superconnect

#endif
