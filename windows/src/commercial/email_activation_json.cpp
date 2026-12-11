#include "commercial/email_activation.hpp"

#include <algorithm>
#include <limits>
#include <utility>

namespace superconnect {
namespace {

bool wipe_bytes(char* bytes, std::size_t size) noexcept {
    auto* value = reinterpret_cast<volatile unsigned char*>(bytes);
    while (size-- != 0) *value++ = 0;
    return true;
}

void wipe_string(std::string& value) noexcept {
    if (!value.empty()) static_cast<void>(wipe_bytes(value.data(), value.size()));
    value.clear();
}

bool valid_utf8(std::string_view value) noexcept {
    for (std::size_t index = 0; index < value.size();) {
        const auto byte = static_cast<unsigned char>(value[index]);
        if (byte <= 0x7F) {
            ++index;
            continue;
        }
        if (byte >= 0xC2 && byte <= 0xDF) {
            if (index + 1 >= value.size()) return false;
            const auto next = static_cast<unsigned char>(value[index + 1]);
            if (next < 0x80 || next > 0xBF) return false;
            index += 2;
            continue;
        }
        if (byte >= 0xE0 && byte <= 0xEF) {
            if (index + 2 >= value.size()) return false;
            const auto next = static_cast<unsigned char>(value[index + 1]);
            const auto last = static_cast<unsigned char>(value[index + 2]);
            if (last < 0x80 || last > 0xBF
                || next < 0x80 || next > 0xBF
                || (byte == 0xE0 && next < 0xA0)
                || (byte == 0xED && next > 0x9F)) {
                return false;
            }
            index += 3;
            continue;
        }
        if (byte >= 0xF0 && byte <= 0xF4) {
            if (index + 3 >= value.size()) return false;
            const auto next = static_cast<unsigned char>(value[index + 1]);
            const auto middle = static_cast<unsigned char>(value[index + 2]);
            const auto last = static_cast<unsigned char>(value[index + 3]);
            if (next < 0x80 || next > 0xBF
                || middle < 0x80 || middle > 0xBF
                || last < 0x80 || last > 0xBF
                || (byte == 0xF0 && next < 0x90)
                || (byte == 0xF4 && next > 0x8F)) {
                return false;
            }
            index += 4;
            continue;
        }
        return false;
    }
    return true;
}

bool valid_text(std::string_view value, std::size_t maximum) noexcept {
    if (value.empty() || value.size() > maximum || !valid_utf8(value)) return false;
    return std::all_of(value.begin(), value.end(), [](char character) {
        return static_cast<unsigned char>(character) >= 0x20U;
    });
}

bool valid_opaque(std::string_view value, std::size_t maximum) noexcept {
    if (!valid_text(value, maximum)) return false;
    return std::all_of(value.begin(), value.end(), [](char character) {
        const auto byte = static_cast<unsigned char>(character);
        return byte <= 0x7EU;
    });
}

void append_utf8(std::string& output, std::uint32_t value) {
    if (value <= 0x7FU) {
        output.push_back(static_cast<char>(value));
    } else if (value <= 0x7FFU) {
        output.push_back(static_cast<char>(0xC0U | (value >> 6U)));
        output.push_back(static_cast<char>(0x80U | (value & 0x3FU)));
    } else if (value <= 0xFFFFU) {
        output.push_back(static_cast<char>(0xE0U | (value >> 12U)));
        output.push_back(static_cast<char>(0x80U | ((value >> 6U) & 0x3FU)));
        output.push_back(static_cast<char>(0x80U | (value & 0x3FU)));
    } else {
        output.push_back(static_cast<char>(0xF0U | (value >> 18U)));
        output.push_back(static_cast<char>(0x80U | ((value >> 12U) & 0x3FU)));
        output.push_back(static_cast<char>(0x80U | ((value >> 6U) & 0x3FU)));
        output.push_back(static_cast<char>(0x80U | (value & 0x3FU)));
    }
}

int hex_value(char value) noexcept {
    if (value >= '0' && value <= '9') return value - '0';
    if (value >= 'a' && value <= 'f') return value - 'a' + 10;
    if (value >= 'A' && value <= 'F') return value - 'A' + 10;
    return -1;
}

class JsonReader final {
public:
    explicit JsonReader(std::string_view input) : input_(input) {}

    bool begin_object() noexcept {
        skip_space();
        if (position_ >= input_.size() || input_[position_] != '{') return false;
        ++position_;
        firstField_ = true;
        return true;
    }

    bool next_field(std::string& key, bool& done) {
        skip_space();
        if (firstField_) {
            firstField_ = false;
            if (position_ < input_.size() && input_[position_] == '}') {
                ++position_;
                done = true;
                return true;
            }
        } else {
            if (position_ < input_.size() && input_[position_] == '}') {
                ++position_;
                done = true;
                return true;
            }
            if (position_ >= input_.size() || input_[position_] != ',') return false;
            ++position_;
            skip_space();
            if (position_ >= input_.size() || input_[position_] == '}') return false;
        }
        if (!string(key, kEmailActivationMaxRequestIdBytes)) return false;
        skip_space();
        if (position_ >= input_.size() || input_[position_] != ':') return false;
        ++position_;
        done = false;
        return true;
    }

    bool string(std::string& output, std::size_t maximum) {
        skip_space();
        if (position_ >= input_.size() || input_[position_] != '"') return false;
        ++position_;
        output.clear();
        while (position_ < input_.size()) {
            const char character = input_[position_++];
            if (character == '"') {
                return output.size() <= maximum && valid_utf8(output);
            }
            if (character == '\\') {
                if (position_ >= input_.size()) return false;
                const char escaped = input_[position_++];
                switch (escaped) {
                case '"': output.push_back('"'); break;
                case '\\': output.push_back('\\'); break;
                case '/': output.push_back('/'); break;
                case 'b': output.push_back('\b'); break;
                case 'f': output.push_back('\f'); break;
                case 'n': output.push_back('\n'); break;
                case 'r': output.push_back('\r'); break;
                case 't': output.push_back('\t'); break;
                case 'u': {
                    const auto first = unicode_escape();
                    if (!first) return false;
                    std::uint32_t codepoint = *first;
                    if (codepoint >= 0xD800U && codepoint <= 0xDBFFU) {
                        if (position_ + 5 > input_.size()
                            || input_[position_] != '\\'
                            || input_[position_ + 1] != 'u') {
                            return false;
                        }
                        position_ += 2;
                        const auto second = unicode_escape();
                        if (!second || *second < 0xDC00U || *second > 0xDFFFU) {
                            return false;
                        }
                        codepoint = 0x10000U
                            + ((codepoint - 0xD800U) << 10U)
                            + (*second - 0xDC00U);
                    } else if (codepoint >= 0xDC00U && codepoint <= 0xDFFFU) {
                        return false;
                    }
                    append_utf8(output, codepoint);
                    break;
                }
                default: return false;
                }
            } else if (static_cast<unsigned char>(character) < 0x20U) {
                return false;
            } else {
                output.push_back(character);
            }
            if (output.size() > maximum) return false;
        }
        return false;
    }

    bool uint64(std::uint64_t& output) noexcept {
        skip_space();
        if (position_ >= input_.size()
            || input_[position_] < '0' || input_[position_] > '9') return false;
        if (input_[position_] == '0'
            && position_ + 1 < input_.size()
            && input_[position_ + 1] >= '0' && input_[position_ + 1] <= '9') {
            return false;
        }
        output = 0;
        while (position_ < input_.size()
               && input_[position_] >= '0' && input_[position_] <= '9') {
            const auto digit = static_cast<std::uint64_t>(input_[position_] - '0');
            if (output > (std::numeric_limits<std::uint64_t>::max() - digit) / 10U) {
                return false;
            }
            output = output * 10U + digit;
            ++position_;
        }
        return true;
    }

    bool end_document() noexcept {
        skip_space();
        return position_ == input_.size();
    }

private:
    std::optional<std::uint32_t> unicode_escape() noexcept {
        if (position_ + 4 > input_.size()) return std::nullopt;
        std::uint32_t value = 0;
        for (std::size_t index = 0; index < 4; ++index) {
            const int digit = hex_value(input_[position_ + index]);
            if (digit < 0) return std::nullopt;
            value = (value << 4U) | static_cast<std::uint32_t>(digit);
        }
        position_ += 4;
        return value;
    }

    void skip_space() noexcept {
        while (position_ < input_.size()) {
            const char value = input_[position_];
            if (value != ' ' && value != '\t' && value != '\r' && value != '\n') break;
            ++position_;
        }
    }

    std::string_view input_;
    std::size_t position_ = 0;
    bool firstField_ = true;
};

bool valid_json_document(std::string_view json) noexcept {
    return json.size() <= kEmailActivationMaxJsonBytes;
}

void append_json_string(std::string& output, std::string_view value) {
    output.push_back('"');
    for (const char character : value) {
        switch (character) {
        case '"': output += "\\\""; break;
        case '\\': output += "\\\\"; break;
        case '\b': output += "\\b"; break;
        case '\f': output += "\\f"; break;
        case '\n': output += "\\n"; break;
        case '\r': output += "\\r"; break;
        case '\t': output += "\\t"; break;
        default: output.push_back(character); break;
        }
    }
    output.push_back('"');
}

template<typename Parser>
bool parse_exact_object(JsonReader& reader, Parser&& parseField) {
    if (!reader.begin_object()) return false;
    while (true) {
        std::string key;
        bool done = false;
        if (!reader.next_field(key, done)) return false;
        if (done) break;
        if (!parseField(key, reader)) return false;
    }
    return reader.end_document();
}

}  // namespace

std::optional<EmailCodeRequest> parse_email_code_request(std::string_view json) {
    if (!valid_json_document(json)) return std::nullopt;
    JsonReader reader(json);
    EmailCodeRequest result;
    unsigned fields = 0;
    const bool valid = parse_exact_object(reader, [&](std::string_view key, JsonReader& value) {
        if (key != "email" || (fields & 1U) != 0) return false;
        if (!value.string(result.email, kEmailActivationMaxEmailBytes)) return false;
        fields |= 1U;
        return valid_text(result.email, kEmailActivationMaxEmailBytes);
    });
    if (!valid || fields != 1U) return std::nullopt;
    return result;
}

std::optional<std::string> serialize_email_code_request(const EmailCodeRequest& request) {
    if (!valid_text(request.email, kEmailActivationMaxEmailBytes)) return std::nullopt;
    std::string output;
    output.reserve(request.email.size() + 10);
    output += "{\"email\":";
    append_json_string(output, request.email);
    output.push_back('}');
    if (output.size() > kEmailActivationMaxJsonBytes) return std::nullopt;
    return output;
}

std::optional<EmailCodeAccepted> parse_email_code_accepted(std::string_view json) {
    if (!valid_json_document(json)) return std::nullopt;
    JsonReader reader(json);
    EmailCodeAccepted result;
    unsigned fields = 0;
    const bool valid = parse_exact_object(reader, [&](std::string_view key, JsonReader& value) {
        if (key == "contract") {
            if ((fields & 1U) != 0) return false;
            std::string contract;
            if (!value.string(contract, sizeof(kEmailActivationContract) - 1)
                || contract != kEmailActivationContract) return false;
            fields |= 1U;
            return true;
        }
        if (key == "requestId") {
            if ((fields & 2U) != 0
                || !value.string(result.requestId, kEmailActivationMaxRequestIdBytes)
                || !valid_opaque(result.requestId, kEmailActivationMaxRequestIdBytes)) {
                return false;
            }
            fields |= 2U;
            return true;
        }
        if (key == "expiresAtUnixSeconds") {
            if ((fields & 4U) != 0 || !value.uint64(result.expiresAtUnixSeconds)) return false;
            fields |= 4U;
            return true;
        }
        if (key == "resendAfterUnixSeconds") {
            if ((fields & 8U) != 0 || !value.uint64(result.resendAfterUnixSeconds)) return false;
            fields |= 8U;
            return true;
        }
        return false;
    });
    if (!valid || fields != 15U || result.expiresAtUnixSeconds == 0
        || result.resendAfterUnixSeconds > result.expiresAtUnixSeconds) {
        return std::nullopt;
    }
    return result;
}

std::optional<VerifyCodeRequest> parse_verify_code_request(std::string_view json) {
    if (!valid_json_document(json)) return std::nullopt;
    JsonReader reader(json);
    std::string requestId;
    std::string rawCode;
    unsigned fields = 0;
    const bool valid = parse_exact_object(reader, [&](std::string_view key, JsonReader& value) {
        if (key == "requestId") {
            if ((fields & 1U) != 0
                || !value.string(requestId, kEmailActivationMaxRequestIdBytes)
                || !valid_opaque(requestId, kEmailActivationMaxRequestIdBytes)) {
                return false;
            }
            fields |= 1U;
            return true;
        }
        if (key == "code") {
            if ((fields & 2U) != 0 || !value.string(rawCode, 6)) return false;
            fields |= 2U;
            return true;
        }
        return false;
    });
    auto code = CodeBuffer::from(rawCode);
    wipe_string(rawCode);
    if (!valid || fields != 3U || !code) return std::nullopt;
    return VerifyCodeRequest(std::move(requestId), std::move(*code));
}

std::optional<std::string> serialize_verify_code_request(const VerifyCodeRequest& request) {
    if (!valid_opaque(request.requestId, kEmailActivationMaxRequestIdBytes)
        || request.code.size() != 6) {
        return std::nullopt;
    }
    std::string output;
    output.reserve(request.requestId.size() + 32);
    output += "{\"requestId\":";
    append_json_string(output, request.requestId);
    output += ",\"code\":";
    append_json_string(output, request.code.view());
    output.push_back('}');
    if (output.size() > kEmailActivationMaxJsonBytes) return std::nullopt;
    return output;
}

std::optional<AccountSession> parse_account_session(std::string_view json) {
    if (!valid_json_document(json)) return std::nullopt;
    JsonReader reader(json);
    std::string contract;
    std::string token;
    std::uint64_t expiresAt = 0;
    unsigned fields = 0;
    const bool valid = parse_exact_object(reader, [&](std::string_view key, JsonReader& value) {
        if (key == "contract") {
            if ((fields & 1U) != 0
                || !value.string(contract, sizeof(kEmailActivationContract) - 1)) return false;
            fields |= 1U;
            return contract == kEmailActivationContract;
        }
        if (key == "sessionToken") {
            if ((fields & 2U) != 0
                || !value.string(token, kEmailActivationMaxSessionTokenBytes)
                || !valid_opaque(token, kEmailActivationMaxSessionTokenBytes)) {
                return false;
            }
            fields |= 2U;
            return true;
        }
        if (key == "expiresAtUnixSeconds") {
            if ((fields & 4U) != 0 || !value.uint64(expiresAt)) return false;
            fields |= 4U;
            return true;
        }
        return false;
    });
    if (!valid || fields != 7U || expiresAt == 0 || token.empty()) {
        wipe_string(token);
        return std::nullopt;
    }
    return AccountSession(std::move(token), expiresAt);
}

}  // namespace superconnect
