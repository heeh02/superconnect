#pragma once

namespace superconnect {

/// Target-bound admission fact. Standard delegates to the verified commercial fence; the private
/// G1 executable admits only its own compile-time internal identity and isolated namespaces.
[[nodiscard]] bool windows_product_internal_test() noexcept;
[[nodiscard]] bool windows_product_uses_commercial_authorization() noexcept;
[[nodiscard]] bool windows_receiver_product_authorized() noexcept;
[[nodiscard]] bool windows_source_product_authorized() noexcept;

}  // namespace superconnect
