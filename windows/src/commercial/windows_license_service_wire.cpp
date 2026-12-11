#include "commercial/windows_license_service_wire.hpp"

#include <algorithm>
#include <array>
#include <cstddef>
#include <cstdint>
#include <limits>
#include <map>
#include <string>
#include <utility>

namespace superconnect {
namespace {

constexpr std::size_t kMaximumJSONBytes = 8'192;
constexpr std::size_t kMaximumIdentifierBytes = 128;
constexpr std::size_t kMaximumChallengeLifetime = 300;
constexpr char kBase64URLAlphabet[] =
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_";

bool valid_opaque(std::string_view value, std::size_t maximum) noexcept {
    if (value.empty() || value.size() > maximum) return false;
    return std::all_of(value.begin(), value.end(), [](unsigned char byte) {
        return byte >= 0x21U && byte <= 0x7EU;
    });
}

bool valid_transaction(std::string_view value) noexcept {
    if (!valid_opaque(value, 64) || value.size() <= 4 || value.substr(0, 4) != "txn_") {
        return false;
    }
    return std::all_of(value.begin(), value.end(), [](unsigned char byte) {
        return (byte >= 'a' && byte <= 'z') || (byte >= 'A' && byte <= 'Z')
            || (byte >= '0' && byte <= '9') || byte == '_' || byte == '-';
    });
}

std::string quote(std::string_view value) {
    std::string output;
    output.reserve(value.size() + 2);
    output.push_back('"');
    for (const char byte : value) {
        if (byte == '"' || byte == '\\') output.push_back('\\');
        output.push_back(byte);
    }
    output.push_back('"');
    return output;
}

void append_u16_be(std::vector<std::uint8_t>& output, std::size_t value) {
    output.push_back(static_cast<std::uint8_t>((value >> 8U) & 0xFFU));
    output.push_back(static_cast<std::uint8_t>(value & 0xFFU));
}

void append_u64_be(std::vector<std::uint8_t>& output, std::uint64_t value) {
    for (int shift = 56; shift >= 0; shift -= 8) {
        output.push_back(static_cast<std::uint8_t>((value >> shift) & 0xFFU));
    }
}

struct Field final {
    enum class Kind : std::uint8_t { string, number, boolean } kind = Kind::string;
    std::string stringValue;
    std::uint64_t numberValue = 0;
    bool booleanValue = false;
};

class FlatJSON final {
public:
    explicit FlatJSON(std::string_view input) : input_(input) {}

    bool parse() {
        if (input_.empty() || input_.size() > kMaximumJSONBytes) return false;
        skip_space();
        if (!take('{')) return false;
        skip_space();
        if (take('}')) return true;
        while (position_ < input_.size()) {
            auto key = string();
            if (!key) return false;
            skip_space();
            if (!take(':')) return false;
            skip_space();
            auto value = field();
            if (!value || !fields_.emplace(std::move(*key), std::move(*value)).second) {
                return false;
            }
            skip_space();
            if (take('}')) return position_ == input_.size();
            if (!take(',')) return false;
            skip_space();
        }
        return false;
    }

    [[nodiscard]] const Field* get(std::string_view key) const noexcept {
        const auto found = fields_.find(std::string(key));
        return found == fields_.end() ? nullptr : &found->second;
    }

    [[nodiscard]] bool exact(std::initializer_list<std::string_view> keys) const {
        if (fields_.size() != keys.size()) return false;
        return std::all_of(keys.begin(), keys.end(), [this](std::string_view key) {
            return get(key) != nullptr;
        });
    }

private:
    void skip_space() noexcept {
        while (position_ < input_.size()) {
            const char value = input_[position_];
            if (value != ' ' && value != '\t' && value != '\r' && value != '\n') break;
            ++position_;
        }
    }

    bool take(char expected) noexcept {
        if (position_ >= input_.size() || input_[position_] != expected) return false;
        ++position_;
        return true;
    }

    std::optional<std::string> string() {
        if (!take('"')) return std::nullopt;
        std::string output;
        while (position_ < input_.size()) {
            const unsigned char byte = static_cast<unsigned char>(input_[position_++]);
            if (byte == '"') return output;
            if (byte == '\\' || byte < 0x20U) return std::nullopt;
            output.push_back(static_cast<char>(byte));
            if (output.size() > kMaximumJSONBytes) return std::nullopt;
        }
        return std::nullopt;
    }

    std::optional<Field> field() {
        if (position_ >= input_.size()) return std::nullopt;
        if (input_[position_] == '"') {
            auto value = string();
            if (!value) return std::nullopt;
            return Field{Field::Kind::string, std::move(*value), 0, false};
        }
        if (input_.substr(position_, 4) == "true") {
            position_ += 4;
            return Field{Field::Kind::boolean, {}, 0, true};
        }
        if (input_.substr(position_, 5) == "false") {
            position_ += 5;
            return Field{Field::Kind::boolean, {}, 0, false};
        }
        const std::size_t start = position_;
        while (position_ < input_.size()
               && input_[position_] >= '0' && input_[position_] <= '9') {
            ++position_;
        }
        if (start == position_) return std::nullopt;
        std::uint64_t value = 0;
        for (std::size_t index = start; index < position_; ++index) {
            const auto digit = static_cast<std::uint64_t>(input_[index] - '0');
            if (value > (std::numeric_limits<std::uint64_t>::max() - digit) / 10U) {
                return std::nullopt;
            }
            value = value * 10U + digit;
        }
        return Field{Field::Kind::number, {}, value, false};
    }

    std::string_view input_;
    std::size_t position_ = 0;
    std::map<std::string, Field> fields_;
};

const std::string* string_field(const FlatJSON& object, std::string_view key) {
    const auto* field = object.get(key);
    return field && field->kind == Field::Kind::string ? &field->stringValue : nullptr;
}

std::optional<std::uint64_t> number_field(const FlatJSON& object, std::string_view key) {
    const auto* field = object.get(key);
    if (!field || field->kind != Field::Kind::number) return std::nullopt;
    return field->numberValue;
}

std::optional<bool> boolean_field(const FlatJSON& object, std::string_view key) {
    const auto* field = object.get(key);
    if (!field || field->kind != Field::Kind::boolean) return std::nullopt;
    return field->booleanValue;
}

std::string operation_name(WindowsCommercialDeviceOperation operation) {
    return operation == WindowsCommercialDeviceOperation::enroll ? "enroll" : "refresh";
}

}  // namespace

std::optional<std::string> windows_base64url_encode(std::span<const std::uint8_t> value) {
    std::string output;
    output.reserve((value.size() * 4U + 2U) / 3U);
    std::size_t index = 0;
    while (index + 2 < value.size()) {
        const auto first = value[index++];
        const auto second = value[index++];
        const auto third = value[index++];
        output.push_back(kBase64URLAlphabet[first >> 2U]);
        output.push_back(kBase64URLAlphabet[((first & 3U) << 4U) | (second >> 4U)]);
        output.push_back(kBase64URLAlphabet[((second & 15U) << 2U) | (third >> 6U)]);
        output.push_back(kBase64URLAlphabet[third & 63U]);
    }
    const auto remaining = value.size() - index;
    if (remaining == 1) {
        const auto first = value[index];
        output.push_back(kBase64URLAlphabet[first >> 2U]);
        output.push_back(kBase64URLAlphabet[(first & 3U) << 4U]);
    } else if (remaining == 2) {
        const auto first = value[index++];
        const auto second = value[index];
        output.push_back(kBase64URLAlphabet[first >> 2U]);
        output.push_back(kBase64URLAlphabet[((first & 3U) << 4U) | (second >> 4U)]);
        output.push_back(kBase64URLAlphabet[(second & 15U) << 2U]);
    }
    return output;
}

std::optional<std::vector<std::uint8_t>> windows_base64url_decode(
    std::string_view value,
    std::size_t exactBytes
) {
    if (value.empty() || value.size() > exactBytes * 2U || value.find('=') != std::string_view::npos
        || value.size() % 4U == 1U) return std::nullopt;
    std::array<int, 256> inverse{};
    inverse.fill(-1);
    for (std::size_t index = 0; index < 64; ++index) {
        inverse[static_cast<unsigned char>(kBase64URLAlphabet[index])] =
            static_cast<int>(index);
    }
    std::vector<std::uint8_t> output;
    output.reserve(value.size() * 3U / 4U);
    std::uint32_t accumulator = 0;
    unsigned bits = 0;
    for (const unsigned char byte : value) {
        const int digit = inverse[byte];
        if (digit < 0) return std::nullopt;
        accumulator = (accumulator << 6U) | static_cast<std::uint32_t>(digit);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            output.push_back(static_cast<std::uint8_t>((accumulator >> bits) & 0xFFU));
        }
    }
    if (bits != 0 && bits != 2 && bits != 4) return std::nullopt;
    if (bits != 0 && (accumulator & ((1U << bits) - 1U)) != 0) return std::nullopt;
    if (output.size() != exactBytes) return std::nullopt;
    const auto canonical = windows_base64url_encode(output);
    if (!canonical || *canonical != value) return std::nullopt;
    return output;
}

std::optional<std::string> windows_store_verification_json(std::string_view transactionId) {
    if (!valid_transaction(transactionId)) return std::nullopt;
    return std::string("{\"storefront\":\"approved-direct-checkout\",\"checkoutSessionId\":")
        + quote(transactionId) + "}";
}

std::optional<std::string> windows_device_challenge_json(
    WindowsCommercialDeviceOperation operation,
    std::string_view audience
) {
    if (!valid_opaque(audience, kMaximumIdentifierBytes)) return std::nullopt;
    return std::string("{\"operation\":") + quote(operation_name(operation))
        + ",\"audience\":" + quote(audience) + "}";
}

std::optional<std::string> windows_device_proof_json(
    const WindowsCommercialDeviceProof& proof
) {
    if (!valid_opaque(proof.challengeId, kMaximumIdentifierBytes)
        || proof.publicKeySEC1.size() != 65 || proof.publicKeySEC1.front() != 0x04
        || proof.signatureDER.empty() || proof.signatureDER.size() > 80
        || proof.signatureDER.front() != 0x30) return std::nullopt;
    const auto publicKey = windows_base64url_encode(proof.publicKeySEC1);
    const auto signature = windows_base64url_encode(proof.signatureDER);
    if (!publicKey || !signature) return std::nullopt;
    return std::string("{\"challengeId\":") + quote(proof.challengeId)
        + ",\"publicKeySEC1Base64URL\":" + quote(*publicKey)
        + ",\"signatureDERBase64URL\":" + quote(*signature) + "}";
}

std::optional<WindowsCommercialPaymentVerification>
parse_windows_payment_verification(std::string_view json) {
    FlatJSON object(json);
    if (!object.parse() || !object.exact({
            "contract", "verified", "changed", "authenticatedServerTimeUnixSeconds"})) {
        return std::nullopt;
    }
    const auto* contract = string_field(object, "contract");
    const auto verified = boolean_field(object, "verified");
    const auto changed = boolean_field(object, "changed");
    const auto serverTime = number_field(object, "authenticatedServerTimeUnixSeconds");
    if (!contract || *contract != kWindowsLicenseHTTPContract || !verified || !changed
        || !serverTime || *serverTime == 0) return std::nullopt;
    return WindowsCommercialPaymentVerification{*verified, *changed, *serverTime};
}

std::optional<WindowsCommercialDeviceChallenge> parse_windows_device_challenge(
    std::string_view json,
    WindowsCommercialDeviceOperation expectedOperation,
    std::string_view expectedAudience
) {
    FlatJSON object(json);
    if (!object.parse() || !object.exact({
            "contract", "operation", "audience", "challengeId", "nonceBase64URL",
            "expiresAtUnixSeconds", "authenticatedServerTimeUnixSeconds"})) {
        return std::nullopt;
    }
    const auto* contract = string_field(object, "contract");
    const auto* operation = string_field(object, "operation");
    const auto* audience = string_field(object, "audience");
    const auto* challengeId = string_field(object, "challengeId");
    const auto* encodedNonce = string_field(object, "nonceBase64URL");
    const auto expires = number_field(object, "expiresAtUnixSeconds");
    const auto serverTime = number_field(object, "authenticatedServerTimeUnixSeconds");
    if (!contract || *contract != kWindowsLicenseHTTPContract || !operation || !audience
        || !challengeId || !encodedNonce || !expires || !serverTime
        || *operation != operation_name(expectedOperation) || *audience != expectedAudience
        || !valid_opaque(*audience, kMaximumIdentifierBytes)
        || !valid_opaque(*challengeId, kMaximumIdentifierBytes)
        || *serverTime == 0 || *expires <= *serverTime
        || *expires - *serverTime > kMaximumChallengeLifetime) return std::nullopt;
    const auto nonce = windows_base64url_decode(*encodedNonce, 32);
    if (!nonce || std::all_of(nonce->begin(), nonce->end(), [](std::uint8_t byte) { return byte == 0; })) {
        return std::nullopt;
    }
    WindowsCommercialDeviceChallenge result{
        expectedOperation, std::string(*audience), std::string(*challengeId), {}, *expires, *serverTime
    };
    std::copy(nonce->begin(), nonce->end(), result.nonce.begin());
    return result;
}

std::optional<WindowsCommercialEnrollmentReceipt>
parse_windows_device_enrollment(std::string_view json) {
    FlatJSON object(json);
    if (!object.parse() || !object.exact({
            "contract", "deviceKeyThumbprintBase64URL", "changed",
            "authenticatedServerTimeUnixSeconds"})) return std::nullopt;
    const auto* contract = string_field(object, "contract");
    const auto* encodedThumbprint = string_field(object, "deviceKeyThumbprintBase64URL");
    const auto changed = boolean_field(object, "changed");
    const auto serverTime = number_field(object, "authenticatedServerTimeUnixSeconds");
    if (!contract || *contract != kWindowsLicenseHTTPContract || !encodedThumbprint || !changed
        || !serverTime || *serverTime == 0) return std::nullopt;
    const auto thumbprint = windows_base64url_decode(*encodedThumbprint, 32);
    if (!thumbprint || std::all_of(thumbprint->begin(), thumbprint->end(),
                                   [](std::uint8_t byte) { return byte == 0; })) return std::nullopt;
    WindowsCommercialEnrollmentReceipt result{ {}, *changed, *serverTime };
    std::copy(thumbprint->begin(), thumbprint->end(), result.deviceKeyThumbprint.begin());
    return result;
}

std::optional<WindowsCommercialGrantResponse> parse_windows_grant_response(
    std::string_view json
) {
    FlatJSON object(json);
    if (!object.parse() || !object.exact({
            "contract", "token", "authenticatedServerTimeUnixSeconds"})) return std::nullopt;
    const auto* contract = string_field(object, "contract");
    const auto* token = string_field(object, "token");
    const auto serverTime = number_field(object, "authenticatedServerTimeUnixSeconds");
    if (!contract || *contract != kWindowsLicenseHTTPContract || !token
        || !valid_opaque(*token, kWindowsLicenseMaximumTokenBytes)
        || !serverTime || *serverTime == 0) return std::nullopt;
    return WindowsCommercialGrantResponse{
        std::vector<std::uint8_t>(token->begin(), token->end()), *serverTime
    };
}

std::optional<std::vector<std::uint8_t>> windows_device_proof_message(
    const WindowsCommercialDeviceChallenge& challenge,
    std::span<const std::uint8_t> publicKeySEC1
) {
    if (!valid_opaque(challenge.audience, kMaximumIdentifierBytes)
        || !valid_opaque(challenge.challengeId, kMaximumIdentifierBytes)
        || challenge.expiresAtUnixSeconds == 0 || publicKeySEC1.size() != 65
        || publicKeySEC1.front() != 0x04
        || std::all_of(challenge.nonce.begin(), challenge.nonce.end(),
                       [](std::uint8_t byte) { return byte == 0; })) return std::nullopt;
    std::vector<std::uint8_t> message;
    message.reserve(18 + 1 + 1 + 2 + challenge.audience.size() + 2
                    + challenge.challengeId.size() + 32 + 8 + publicKeySEC1.size());
    constexpr std::string_view domain = "SC-DEVICE-PROOF-v1";
    message.insert(message.end(), domain.begin(), domain.end());
    message.push_back(0);
    message.push_back(static_cast<std::uint8_t>(challenge.operation));
    append_u16_be(message, challenge.audience.size());
    message.insert(message.end(), challenge.audience.begin(), challenge.audience.end());
    append_u16_be(message, challenge.challengeId.size());
    message.insert(message.end(), challenge.challengeId.begin(), challenge.challengeId.end());
    message.insert(message.end(), challenge.nonce.begin(), challenge.nonce.end());
    append_u64_be(message, challenge.expiresAtUnixSeconds);
    message.insert(message.end(), publicKeySEC1.begin(), publicKeySEC1.end());
    return message;
}

}  // namespace superconnect
