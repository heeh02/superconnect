#pragma once

#include "commercial/email_activation.hpp"

#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect {

/// Parses only the browser callback emitted by the approved direct-checkout page. The returned
/// value is still an opaque provider reference and has no authorization meaning.
[[nodiscard]] std::optional<std::string> parse_windows_checkout_transaction(
    std::string_view callback
);

/// A durable account-deletion fence rejects callbacks unless the callback is causally tied to
/// the exact explicit checkout operation currently owned by the reauthenticated account session.
[[nodiscard]] bool windows_checkout_callback_may_persist(
    bool accountDeletionInFlight,
    bool accountDeletionFenced,
    const std::optional<ActivationOperation>& checkoutOperation,
    const EmailActivationSnapshot& activation
) noexcept;

inline constexpr std::uintptr_t kWindowsCheckoutCopyDataId =
    static_cast<std::uintptr_t>(0x53435F434845434BULL);

}  // namespace superconnect
