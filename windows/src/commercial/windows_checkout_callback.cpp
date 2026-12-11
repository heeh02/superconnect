#include "commercial/windows_checkout_callback.hpp"

#include <cstddef>

namespace superconnect {
namespace {

constexpr std::string_view kPrefix =
    "superconnect://checkout?transactionId=";
constexpr std::size_t kMaximumCallbackBytes = 2'048;
constexpr std::size_t kMaximumTransactionBytes = 64;

int hex_value(char value) noexcept {
    if (value >= '0' && value <= '9') return value - '0';
    if (value >= 'a' && value <= 'f') return value - 'a' + 10;
    if (value >= 'A' && value <= 'F') return value - 'A' + 10;
    return -1;
}

bool valid_transaction_id(std::string_view value) noexcept {
    if (value.size() <= 4 || value.size() > kMaximumTransactionBytes
        || value.substr(0, 4) != "txn_") {
        return false;
    }
    for (const unsigned char byte : value) {
        const bool alpha = (byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z');
        const bool digit = byte >= '0' && byte <= '9';
        if (!alpha && !digit && byte != '_' && byte != '-') return false;
    }
    return true;
}

}  // namespace

std::optional<std::string> parse_windows_checkout_transaction(std::string_view callback) {
    if (callback.size() > kMaximumCallbackBytes || callback.substr(0, kPrefix.size()) != kPrefix) {
        return std::nullopt;
    }
    const auto encoded = callback.substr(kPrefix.size());
    if (encoded.empty()) return std::nullopt;

    std::string decoded;
    decoded.reserve(encoded.size());
    for (std::size_t index = 0; index < encoded.size(); ++index) {
        const char value = encoded[index];
        if (value == '+' || value == '&' || value == '#' || value == '?') {
            return std::nullopt;
        }
        if (value == '%') {
            if (index + 2 >= encoded.size()) return std::nullopt;
            const int high = hex_value(encoded[index + 1]);
            const int low = hex_value(encoded[index + 2]);
            if (high < 0 || low < 0) return std::nullopt;
            decoded.push_back(static_cast<char>((high << 4) | low));
            index += 2;
        } else {
            decoded.push_back(value);
        }
        if (decoded.size() > kMaximumTransactionBytes) return std::nullopt;
    }
    if (!valid_transaction_id(decoded)) return std::nullopt;
    return decoded;
}

bool windows_checkout_callback_may_persist(
    bool accountDeletionInFlight,
    bool accountDeletionFenced,
    const std::optional<ActivationOperation>& checkoutOperation,
    const EmailActivationSnapshot& activation
) noexcept {
    if (accountDeletionInFlight) return false;
    if (!accountDeletionFenced) return true;
    return activation.sessionPresent
        && activation.state == EmailActivationState::openingDirectCheckout
        && checkoutOperation && *checkoutOperation == activation.operation;
}

}  // namespace superconnect
