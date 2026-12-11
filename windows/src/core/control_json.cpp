#include "core/control_json.hpp"

#include <charconv>
#include <cctype>
#include <vector>

namespace superconnect::control_json {
namespace {

void skip_space(std::string_view json, std::size_t& cursor) {
    while (cursor < json.size()
           && std::isspace(static_cast<unsigned char>(json[cursor]))) {
        ++cursor;
    }
}

std::optional<std::size_t> string_end(std::string_view json, std::size_t start) {
    if (start >= json.size() || json[start] != '"') return std::nullopt;
    for (std::size_t cursor = start + 1; cursor < json.size(); ++cursor) {
        const unsigned char value = static_cast<unsigned char>(json[cursor]);
        if (value == '"') return cursor + 1;
        if (value < 0x20) return std::nullopt;
        if (value != '\\') continue;
        if (++cursor >= json.size()) return std::nullopt;
        if (json[cursor] == 'u') {
            if (cursor + 4 >= json.size()) return std::nullopt;
            for (int index = 0; index < 4; ++index) {
                if (!std::isxdigit(static_cast<unsigned char>(json[++cursor]))) {
                    return std::nullopt;
                }
            }
        } else if (std::string_view("\"\\/bfnrt").find(json[cursor])
                   == std::string_view::npos) {
            return std::nullopt;
        }
    }
    return std::nullopt;
}

std::optional<std::size_t> value_end(std::string_view json, std::size_t start) {
    if (start >= json.size()) return std::nullopt;
    if (json[start] == '"') return string_end(json, start);
    if (json[start] == '{' || json[start] == '[') {
        std::vector<char> closers;
        closers.reserve(8);
        closers.push_back(json[start] == '{' ? '}' : ']');
        for (std::size_t cursor = start + 1; cursor < json.size(); ++cursor) {
            if (json[cursor] == '"') {
                const auto end = string_end(json, cursor);
                if (!end) return std::nullopt;
                cursor = *end - 1;
            } else if (json[cursor] == '{' || json[cursor] == '[') {
                if (closers.size() >= 64) return std::nullopt;
                closers.push_back(json[cursor] == '{' ? '}' : ']');
            } else if (json[cursor] == '}' || json[cursor] == ']') {
                if (closers.empty() || json[cursor] != closers.back()) return std::nullopt;
                closers.pop_back();
                if (closers.empty()) return cursor + 1;
            }
        }
        return std::nullopt;
    }
    auto cursor = start;
    while (cursor < json.size() && json[cursor] != ',' && json[cursor] != '}'
           && !std::isspace(static_cast<unsigned char>(json[cursor]))) {
        ++cursor;
    }
    return cursor == start ? std::nullopt : std::optional<std::size_t>(cursor);
}

struct FieldLookup {
    std::optional<std::string_view> value;
    std::size_t matches = 0;
    bool valid = false;
};

FieldLookup lookup_field(std::string_view json, std::string_view key) {
    std::size_t cursor = 0;
    skip_space(json, cursor);
    if (cursor >= json.size() || json[cursor++] != '{') return {};
    FieldLookup lookup;
    while (true) {
        skip_space(json, cursor);
        if (cursor >= json.size()) return {};
        if (json[cursor] == '}') {
            ++cursor;
            skip_space(json, cursor);
            if (cursor != json.size()) return {};
            lookup.valid = true;
            return lookup;
        }
        const std::size_t keyStart = cursor;
        const auto keyEnd = string_end(json, keyStart);
        if (!keyEnd) return {};
        const auto rawKey = json.substr(keyStart + 1, *keyEnd - keyStart - 2);
        const bool exactKey = rawKey.find('\\') == std::string_view::npos && rawKey == key;
        cursor = *keyEnd;
        skip_space(json, cursor);
        if (cursor >= json.size() || json[cursor++] != ':') return {};
        skip_space(json, cursor);
        const std::size_t start = cursor;
        const auto end = value_end(json, start);
        if (!end) return {};
        if (exactKey) {
            ++lookup.matches;
            if (lookup.matches == 1) lookup.value = json.substr(start, *end - start);
        }
        cursor = *end;
        skip_space(json, cursor);
        if (cursor >= json.size()) return {};
        if (json[cursor] == ',') {
            ++cursor;
            continue;
        }
        if (json[cursor] != '}') return {};
    }
}

std::optional<std::string_view> field_value(std::string_view json, std::string_view key) {
    const auto lookup = lookup_field(json, key);
    if (!lookup.valid || lookup.matches != 1) return std::nullopt;
    return lookup.value;
}

int hex_digit(char value) {
    if (value >= '0' && value <= '9') return value - '0';
    if (value >= 'a' && value <= 'f') return value - 'a' + 10;
    if (value >= 'A' && value <= 'F') return value - 'A' + 10;
    return -1;
}

void append_utf8(std::string& output, std::uint32_t scalar) {
    if (scalar <= 0x7f) {
        output.push_back(static_cast<char>(scalar));
    } else if (scalar <= 0x7ff) {
        output.push_back(static_cast<char>(0xc0 | (scalar >> 6)));
        output.push_back(static_cast<char>(0x80 | (scalar & 0x3f)));
    } else {
        output.push_back(static_cast<char>(0xe0 | (scalar >> 12)));
        output.push_back(static_cast<char>(0x80 | ((scalar >> 6) & 0x3f)));
        output.push_back(static_cast<char>(0x80 | (scalar & 0x3f)));
    }
}

}  // namespace

std::optional<std::string> string(std::string_view json, std::string_view key) {
    const auto valueSpan = field_value(json, key);
    if (!valueSpan || valueSpan->size() < 2 || valueSpan->front() != '"'
        || valueSpan->back() != '"') {
        return std::nullopt;
    }
    std::string output;
    for (std::size_t cursor = 1; cursor + 1 < valueSpan->size(); ++cursor) {
        const char value = (*valueSpan)[cursor];
        if (value == '"') {
            return std::nullopt;
        }
        if (value != '\\') {
            output.push_back(value);
            continue;
        }
        if (++cursor + 1 >= valueSpan->size()) return std::nullopt;
        switch ((*valueSpan)[cursor]) {
        case '"': output.push_back('"'); break;
        case '\\': output.push_back('\\'); break;
        case '/': output.push_back('/'); break;
        case 'b': output.push_back('\b'); break;
        case 'f': output.push_back('\f'); break;
        case 'n': output.push_back('\n'); break;
        case 'r': output.push_back('\r'); break;
        case 't': output.push_back('\t'); break;
        case 'u': {
            if (cursor + 4 >= valueSpan->size()) return std::nullopt;
            std::uint32_t scalar = 0;
            for (int index = 0; index < 4; ++index) {
                const int digit = hex_digit((*valueSpan)[++cursor]);
                if (digit < 0) return std::nullopt;
                scalar = (scalar << 4) | static_cast<std::uint32_t>(digit);
            }
            append_utf8(output, scalar);
            break;
        }
        default: return std::nullopt;
        }
    }
    return output;
}

std::optional<std::string> object(std::string_view json, std::string_view key) {
    const auto valueSpan = field_value(json, key);
    if (!valueSpan || valueSpan->size() < 2 || valueSpan->front() != '{'
        || valueSpan->back() != '}') {
        return std::nullopt;
    }
    return std::string(*valueSpan);
}

std::optional<std::size_t> member_count(std::string_view json, std::string_view key) {
    const auto lookup = lookup_field(json, key);
    return lookup.valid ? std::optional<std::size_t>(lookup.matches) : std::nullopt;
}

std::optional<std::int64_t> integer(std::string_view json, std::string_view key) {
    const auto valueSpan = field_value(json, key);
    if (!valueSpan || valueSpan->empty()) return std::nullopt;
    if ((valueSpan->size() > 1 && valueSpan->front() == '0')
        || (valueSpan->size() > 2 && valueSpan->front() == '-' && (*valueSpan)[1] == '0')) {
        return std::nullopt;
    }
    const char* first = valueSpan->data();
    const char* last = valueSpan->data() + valueSpan->size();
    std::int64_t output = 0;
    const auto result = std::from_chars(first, last, output);
    if (result.ec != std::errc{} || result.ptr != last) return std::nullopt;
    return output;
}

std::optional<bool> boolean(std::string_view json, std::string_view key) {
    const auto valueSpan = field_value(json, key);
    if (!valueSpan) return std::nullopt;
    if (*valueSpan == "true") return true;
    if (*valueSpan == "false") return false;
    return std::nullopt;
}

std::string escape(std::string_view value) {
    std::string output;
    output.reserve(value.size() + 8);
    for (const unsigned char byte : value) {
        switch (byte) {
        case '"': output += "\\\""; break;
        case '\\': output += "\\\\"; break;
        case '\b': output += "\\b"; break;
        case '\f': output += "\\f"; break;
        case '\n': output += "\\n"; break;
        case '\r': output += "\\r"; break;
        case '\t': output += "\\t"; break;
        default:
            if (byte >= 0x20) output.push_back(static_cast<char>(byte));
            break;
        }
    }
    return output;
}

}  // namespace superconnect::control_json
