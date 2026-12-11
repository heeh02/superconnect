#include "win/windows_commercial_runtime.hpp"

#include <algorithm>
#include <initializer_list>
#include <limits>
#include <string>
#include <utility>

namespace superconnect {
namespace {

enum class JsonKind : std::uint8_t { nullValue, string, number, object, array };

struct JsonValue final {
    JsonKind kind = JsonKind::nullValue;
    std::string text;
    std::uint64_t number = 0;
    std::vector<std::pair<std::string, JsonValue>> fields;
    std::vector<JsonValue> elements;

    [[nodiscard]] const JsonValue* field(std::string_view name) const noexcept {
        const auto found = std::find_if(fields.begin(), fields.end(), [name](const auto& entry) {
            return entry.first == name;
        });
        return found == fields.end() ? nullptr : &found->second;
    }

    [[nodiscard]] bool exact(std::initializer_list<std::string_view> names) const noexcept {
        return kind == JsonKind::object && fields.size() == names.size()
            && std::all_of(names.begin(), names.end(), [this](std::string_view name) {
                return field(name) != nullptr;
            });
    }
};

class RuntimeJsonReader final {
public:
    explicit RuntimeJsonReader(std::string_view input) : input_(input) {}

    [[nodiscard]] bool parse(JsonValue& output) {
        if (input_.empty() || input_.size() > 64 * 1024 || !value(output, 0)) return false;
        space();
        return position_ == input_.size();
    }

private:
    bool value(JsonValue& output, unsigned depth) {
        if (depth > 5) return false;
        space();
        if (position_ >= input_.size()) return false;
        if (input_[position_] == '"') {
            output.kind = JsonKind::string;
            return string(output.text);
        }
        if (input_[position_] == '{') return object(output, depth + 1);
        if (input_[position_] == '[') return array(output, depth + 1);
        if (input_.substr(position_, 4) == "null") {
            position_ += 4;
            output.kind = JsonKind::nullValue;
            return true;
        }
        output.kind = JsonKind::number;
        return number(output.number);
    }

    bool object(JsonValue& output, unsigned depth) {
        output.kind = JsonKind::object;
        ++position_;
        space();
        if (take('}')) return true;
        while (output.fields.size() < 32) {
            std::string key;
            if (!string(key)) return false;
            if (std::any_of(output.fields.begin(), output.fields.end(), [&key](const auto& entry) {
                    return entry.first == key;
                })) return false;
            space();
            if (!take(':')) return false;
            JsonValue fieldValue;
            if (!value(fieldValue, depth)) return false;
            output.fields.emplace_back(std::move(key), std::move(fieldValue));
            space();
            if (take('}')) return true;
            if (!take(',')) return false;
            space();
        }
        return false;
    }

    bool array(JsonValue& output, unsigned depth) {
        output.kind = JsonKind::array;
        ++position_;
        space();
        if (take(']')) return true;
        while (output.elements.size() < 64) {
            JsonValue element;
            if (!value(element, depth)) return false;
            output.elements.push_back(std::move(element));
            space();
            if (take(']')) return true;
            if (!take(',')) return false;
            space();
        }
        return false;
    }

    bool string(std::string& output) {
        space();
        if (!take('"')) return false;
        while (position_ < input_.size()) {
            const unsigned char byte = static_cast<unsigned char>(input_[position_++]);
            if (byte == '"') return output.size() <= 32 * 1024;
            if (byte == '\\') {
                if (position_ >= input_.size()) return false;
                const char escaped = input_[position_++];
                if (escaped == '"' || escaped == '\\' || escaped == '/') {
                    output.push_back(escaped);
                } else if (escaped == 'b') output.push_back('\b');
                else if (escaped == 'f') output.push_back('\f');
                else if (escaped == 'n') output.push_back('\n');
                else if (escaped == 'r') output.push_back('\r');
                else if (escaped == 't') output.push_back('\t');
                else return false;
            } else {
                if (byte < 0x20U || byte > 0x7EU) return false;
                output.push_back(static_cast<char>(byte));
            }
            if (output.size() > 32 * 1024) return false;
        }
        return false;
    }

    bool number(std::uint64_t& output) {
        space();
        if (position_ >= input_.size() || input_[position_] < '0' || input_[position_] > '9') {
            return false;
        }
        if (input_[position_] == '0' && position_ + 1 < input_.size()
            && input_[position_ + 1] >= '0' && input_[position_ + 1] <= '9') return false;
        output = 0;
        while (position_ < input_.size()
               && input_[position_] >= '0' && input_[position_] <= '9') {
            const auto digit = static_cast<std::uint64_t>(input_[position_] - '0');
            if (output > (std::numeric_limits<std::uint64_t>::max() - digit) / 10U) return false;
            output = output * 10U + digit;
            ++position_;
        }
        return true;
    }

    void space() noexcept {
        while (position_ < input_.size()
               && (input_[position_] == ' ' || input_[position_] == '\t'
                   || input_[position_] == '\r' || input_[position_] == '\n')) ++position_;
    }

    bool take(char expected) noexcept {
        if (position_ >= input_.size() || input_[position_] != expected) return false;
        ++position_;
        return true;
    }

    std::string_view input_;
    std::size_t position_ = 0;
};

const std::string* string_value(const JsonValue* value) noexcept {
    return value && value->kind == JsonKind::string ? &value->text : nullptr;
}

std::optional<std::uint64_t> number_value(const JsonValue* value) noexcept {
    return value && value->kind == JsonKind::number
        ? std::optional(value->number) : std::nullopt;
}

bool optional_number(const JsonValue* value, std::optional<std::uint64_t>& output) noexcept {
    if (!value) return false;
    if (value->kind == JsonKind::nullValue) {
        output.reset();
        return true;
    }
    if (value->kind != JsonKind::number) return false;
    output = value->number;
    return true;
}

bool optional_string(const JsonValue* value, std::optional<std::string>& output) {
    if (!value) return false;
    if (value->kind == JsonKind::nullValue) {
        output.reset();
        return true;
    }
    if (value->kind != JsonKind::string) return false;
    output = value->text;
    return true;
}

bool bounded_ascii(std::string_view value, std::size_t maximum) noexcept {
    return !value.empty() && value.size() <= maximum
        && std::all_of(value.begin(), value.end(), [](unsigned char byte) {
            return byte >= 0x21U && byte <= 0x7EU;
        });
}

std::optional<std::string> strict_https_origin(std::string_view value) {
    if (value.size() < 9 || value.size() > 2048 || value.substr(0, 8) != "https://"
        || value.find_first_of("@?#\\\"'\r\n\t ") != std::string_view::npos) return std::nullopt;
    std::string normalized(value);
    if (normalized.back() == '/') normalized.pop_back();
    const auto host = std::string_view(normalized).substr(8);
    if (host.empty() || host.find('/') != std::string_view::npos) return std::nullopt;
    return normalized;
}

bool base64url(std::string_view value, std::size_t minimum, std::size_t maximum) noexcept {
    return value.size() >= minimum && value.size() <= maximum
        && std::all_of(value.begin(), value.end(), [](unsigned char byte) {
            return (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z')
                || (byte >= '0' && byte <= '9') || byte == '-' || byte == '_';
        });
}

std::optional<std::vector<std::uint8_t>> decode_base64url(std::string_view value) {
    if (!base64url(value, 1, 2048)) return std::nullopt;
    std::vector<std::uint8_t> output;
    output.reserve(value.size() * 3 / 4 + 1);
    std::uint32_t accumulator = 0;
    unsigned bits = 0;
    for (const unsigned char byte : value) {
        int digit = -1;
        if (byte >= 'A' && byte <= 'Z') digit = byte - 'A';
        else if (byte >= 'a' && byte <= 'z') digit = byte - 'a' + 26;
        else if (byte >= '0' && byte <= '9') digit = byte - '0' + 52;
        else if (byte == '-') digit = 62;
        else if (byte == '_') digit = 63;
        if (digit < 0) return std::nullopt;
        accumulator = (accumulator << 6U) | static_cast<std::uint32_t>(digit);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            output.push_back(static_cast<std::uint8_t>((accumulator >> bits) & 0xFFU));
        }
    }
    if ((bits != 0 && bits != 2 && bits != 4)
        || (bits != 0 && (accumulator & ((1U << bits) - 1U)) != 0)) return std::nullopt;
    return output;
}

bool parse_access(const JsonValue& value, WindowsCommercialRuntimeAccess& output) {
    if (!value.exact({
            "applicationId", "clientTargetId", "status", "capabilities", "issuedAt",
            "validUntil", "offlineUntil", "entitlementVersion", "policyRevision",
            "safeReasonCode", "deviceId", "licenseEnvelope"})) return false;
    const auto* application = string_value(value.field("applicationId"));
    const auto* target = string_value(value.field("clientTargetId"));
    const auto* status = string_value(value.field("status"));
    const auto issued = number_value(value.field("issuedAt"));
    const auto entitlement = number_value(value.field("entitlementVersion"));
    const auto policy = number_value(value.field("policyRevision"));
    const auto* capabilities = value.field("capabilities");
    if (!application || *application != "superconnect" || !target
        || *target != "superconnect.windows.direct" || !status || !issued || *issued == 0
        || !entitlement || !policy || !capabilities || capabilities->kind != JsonKind::array
        || capabilities->elements.size() > 32) return false;
    output.status = *status;
    output.issuedAt = *issued;
    output.entitlementVersion = *entitlement;
    output.policyRevision = *policy;
    if (!optional_number(value.field("validUntil"), output.validUntil)
        || !optional_number(value.field("offlineUntil"), output.offlineUntil)
        || !optional_string(value.field("safeReasonCode"), output.safeReasonCode)
        || !optional_string(value.field("deviceId"), output.deviceId)
        || !optional_string(value.field("licenseEnvelope"), output.licenseEnvelope)) return false;
    for (const auto& capability : capabilities->elements) {
        if (capability.kind != JsonKind::string || !bounded_ascii(capability.text, 128)
            || std::find(output.capabilities.begin(), output.capabilities.end(), capability.text)
                != output.capabilities.end()) return false;
        output.capabilities.push_back(capability.text);
    }
    return output.status == "locked" || output.status == "active"
        || output.status == "grace" || output.status == "revoked";
}

bool parse_action(const JsonValue& value, WindowsCommercialRuntimeOutcome& output) {
    const auto* type = string_value(value.field("type"));
    if (!type) return false;
    if (*type == "open_hosted_url" && value.exact({"type", "url", "expiresAt"})) {
        const auto* url = string_value(value.field("url"));
        const auto expires = number_value(value.field("expiresAt"));
        if (!url || !bounded_ascii(*url, 4096) || !expires || *expires == 0) return false;
        output.action = WindowsCommercialRuntimeAction::openHostedUrl;
        output.actionValue = *url;
        output.actionExpiresAt = *expires;
        return true;
    }
    if (*type == "sign_device_challenge"
        && value.exact({"type", "challengeId", "payloadBase64url", "expiresAt"})) {
        const auto* challenge = string_value(value.field("challengeId"));
        const auto* payload = string_value(value.field("payloadBase64url"));
        const auto expires = number_value(value.field("expiresAt"));
        if (!challenge || !bounded_ascii(*challenge, 256) || !payload
            || !base64url(*payload, 1, 4096) || !expires || *expires == 0) return false;
        output.action = WindowsCommercialRuntimeAction::signDeviceChallenge;
        output.actionValue = *challenge;
        output.actionPayload = *payload;
        output.actionExpiresAt = *expires;
        return true;
    }
    if (*type == "wait" && value.exact({"type"})) {
        output.action = WindowsCommercialRuntimeAction::wait;
        return true;
    }
    if (*type == "complete" && value.exact({"type"})) {
        output.action = WindowsCommercialRuntimeAction::complete;
        return true;
    }
    if (*type == "upgrade_sdk" && value.exact({"type", "minimumVersion"})) {
        const auto* version = string_value(value.field("minimumVersion"));
        if (!version || !bounded_ascii(*version, 64)) return false;
        output.action = WindowsCommercialRuntimeAction::upgradeSdk;
        output.actionValue = *version;
        return true;
    }
    return false;
}

}  // namespace

bool WindowsCommercialRuntimeConfiguration::trusts(std::string_view url) const noexcept {
    return std::any_of(
        trustedHostedFlowOrigins.begin(), trustedHostedFlowOrigins.end(),
        [url](const std::string& origin) {
            return url == origin || (url.size() > origin.size()
                && url.substr(0, origin.size()) == origin && url[origin.size()] == '/');
        }
    ) && url.find_first_of("\\\r\n\t#") == std::string_view::npos;
}

std::optional<std::string> WindowsCommercialRuntimeConfiguration::sdk_json(
    std::string_view installationId,
    std::string_view publicKeyThumbprint
) const {
    if (!base64url(installationId, 43, 128)
        || !base64url(publicKeyThumbprint, 43, 128)) return std::nullopt;
    std::string origins;
    for (const auto& origin : trustedHostedFlowOrigins) {
        if (!origins.empty()) origins.push_back(',');
        origins += "\"" + origin + "\"";
    }
    return std::string("{\"contract\":\"COMMERCIAL-SDK-C-v1\",\"serviceOrigin\":\"")
        + serviceOrigin + "\",\"applicationId\":\"" + applicationId
        + "\",\"clientTargetId\":\"" + clientTargetId + "\",\"environment\":\""
        + environment + "\",\"sdk\":{\"name\":\"" + sdkName + "\",\"version\":\""
        + sdkVersion + "\",\"platform\":\"" + sdkPlatform
        + "\"},\"device\":{\"installationId\":\"" + std::string(installationId)
        + "\",\"publicKeyThumbprint\":\"" + std::string(publicKeyThumbprint)
        + "\"},\"trustedHostedFlowOrigins\":[" + origins + "]}";
}

std::optional<WindowsCommercialRuntimeConfiguration>
parse_windows_commercial_runtime_configuration(std::string_view json) {
    if (json.size() > 16 * 1024) return std::nullopt;
    JsonValue root;
    RuntimeJsonReader reader(json);
    if (!reader.parse(root) || !root.exact({
            "contract", "serviceOrigin", "applicationId", "clientTargetId", "environment",
            "sdk", "trustedHostedFlowOrigins"})) return std::nullopt;
    const auto* contract = string_value(root.field("contract"));
    const auto* origin = string_value(root.field("serviceOrigin"));
    const auto* application = string_value(root.field("applicationId"));
    const auto* target = string_value(root.field("clientTargetId"));
    const auto* environment = string_value(root.field("environment"));
    const auto* sdk = root.field("sdk");
    const auto* origins = root.field("trustedHostedFlowOrigins");
    if (!contract || *contract != "COMMERCIAL-SDK-C-v1" || !origin || !application
        || *application != "superconnect" || !target
        || *target != "superconnect.windows.direct" || !environment
        || (*environment != "production" && *environment != "sandbox") || !sdk
        || !sdk->exact({"name", "version", "platform"}) || !origins
        || origins->kind != JsonKind::array || origins->elements.empty()
        || origins->elements.size() > 8) return std::nullopt;
    const auto* sdkName = string_value(sdk->field("name"));
    const auto* sdkVersion = string_value(sdk->field("version"));
    const auto* sdkPlatform = string_value(sdk->field("platform"));
    const auto serviceOrigin = strict_https_origin(*origin);
    if (!sdkName || *sdkName != "commercial-sdk-c" || !sdkVersion
        || (*sdkVersion != "1.0.0" && *sdkVersion != "1.1.0")
        || !sdkPlatform || *sdkPlatform != "windows") {
        return std::nullopt;
    }
    std::vector<std::string> trustedOrigins;
    for (const auto& value : origins->elements) {
        if (value.kind != JsonKind::string) return std::nullopt;
        const auto trusted = strict_https_origin(value.text);
        if (!trusted || std::find(trustedOrigins.begin(), trustedOrigins.end(), *trusted)
            != trustedOrigins.end()) return std::nullopt;
        trustedOrigins.push_back(*trusted);
    }
    if (!serviceOrigin || std::find(
            trustedOrigins.begin(), trustedOrigins.end(), *serviceOrigin)
            == trustedOrigins.end()) return std::nullopt;
    return WindowsCommercialRuntimeConfiguration{
        *serviceOrigin, *application, *target, *environment, *sdkName, *sdkVersion, *sdkPlatform,
        std::move(trustedOrigins),
    };
}

std::optional<WindowsCommercialRuntimeTrust>
parse_windows_commercial_runtime_trust(std::string_view json) {
    if (json.size() > 16 * 1024) return std::nullopt;
    JsonValue root;
    RuntimeJsonReader reader(json);
    if (!reader.parse(root) || !root.exact({
            "contract", "environment", "issuer", "keyId", "audience",
            "verificationKeySEC1Base64URL"})) return std::nullopt;
    const auto* contract = string_value(root.field("contract"));
    const auto* environment = string_value(root.field("environment"));
    const auto* issuer = string_value(root.field("issuer"));
    const auto* keyId = string_value(root.field("keyId"));
    const auto* audience = string_value(root.field("audience"));
    const auto* encodedKey = string_value(root.field("verificationKeySEC1Base64URL"));
    const auto normalizedIssuer = issuer ? strict_https_origin(*issuer) : std::nullopt;
    const auto key = encodedKey ? decode_base64url(*encodedKey) : std::nullopt;
    if (!contract || *contract != "superconnect.windows-commercial-runtime-trust.v1"
        || !environment || (*environment != "production" && *environment != "sandbox")
        || !normalizedIssuer || !keyId || !bounded_ascii(*keyId, 128)
        || !audience || *audience != kWindowsCommercialRuntimeAudience
        || !key || key->size() != 65 || key->front() != 0x04) return std::nullopt;
    return WindowsCommercialRuntimeTrust{
        *environment, *normalizedIssuer, *keyId, *audience, *key,
    };
}

std::optional<WindowsCommercialRuntimeOutcome>
parse_windows_commercial_runtime_outcome(std::string_view json) {
    JsonValue root;
    RuntimeJsonReader reader(json);
    if (!reader.parse(root) || !root.exact({
            "contract", "runtimeSessionId", "sessionVersion", "state", "access",
            "nextAction"})) return std::nullopt;
    const auto* contract = string_value(root.field("contract"));
    const auto* session = string_value(root.field("runtimeSessionId"));
    const auto version = number_value(root.field("sessionVersion"));
    const auto* state = string_value(root.field("state"));
    const auto* access = root.field("access");
    const auto* action = root.field("nextAction");
    if (!contract || *contract != "COMMERCIAL-SDK-C-OUTCOME-v1" || !session
        || !bounded_ascii(*session, 256) || !version || *version == 0 || !state
        || !access || !action) return std::nullopt;
    WindowsCommercialRuntimeOutcome output;
    output.runtimeSessionId = *session;
    output.sessionVersion = *version;
    output.state = *state;
    if (!parse_access(*access, output.access) || !parse_action(*action, output)) return std::nullopt;
    const bool stateMatches = ((*state == "active" && output.access.status == "active")
        || (*state == "grace" && output.access.status == "grace")
        || (*state == "revoked" && output.access.status == "revoked")
        || ((*state == "created" || *state == "requires_hosted_flow" || *state == "pending"
             || *state == "device_required" || *state == "issuing" || *state == "locked"
             || *state == "incompatible_sdk") && output.access.status == "locked"));
    return stateMatches ? std::optional(std::move(output)) : std::nullopt;
}

bool windows_commercial_runtime_token_has_key_id(
    std::string_view token,
    std::string_view expectedKeyId
) noexcept {
    const auto first = token.find('.');
    if (first == std::string_view::npos || token.find('.', first + 1) == std::string_view::npos
        || token.find('.', token.find('.', first + 1) + 1) != std::string_view::npos) return false;
    const auto decoded = decode_base64url(token.substr(0, first));
    if (!decoded || decoded->empty()) return false;
    const std::string_view header(
        reinterpret_cast<const char*>(decoded->data()), decoded->size());
    JsonValue root;
    RuntimeJsonReader reader(header);
    if (!reader.parse(root) || !root.exact({"alg", "typ", "kid"})) return false;
    const auto* algorithm = string_value(root.field("alg"));
    const auto* type = string_value(root.field("typ"));
    const auto* key = string_value(root.field("kid"));
    return algorithm && *algorithm == "ES256" && type && *type == "SC-LICENSE-v1"
        && key && *key == expectedKeyId;
}

}  // namespace superconnect
