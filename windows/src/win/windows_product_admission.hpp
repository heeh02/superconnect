#pragma once

namespace superconnect {

/// Reject mixed development/Standard listeners and peer stores before any I/O.
[[nodiscard]] bool windows_product_profile_valid() noexcept;

}  // namespace superconnect
