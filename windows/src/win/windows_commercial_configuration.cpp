#include "win/windows_commercial_configuration.hpp"

#include "commercial/windows_license_service_wire.hpp"

#include <algorithm>
#include <array>
#include <climits>
#include <cstddef>
#include <filesystem>
#include <fstream>
#include <initializer_list>
#include <map>
#include <optional>
#include <string>
#include <string_view>
#include <utility>

#ifdef _WIN32
#include <windows.h>
#endif

namespace superconnect {
namespace {

bool valid_opaque(std::string_view value, std::size_t maximum) noexcept {
    if (value.empty() || value.size() > maximum) return false;
    return std::all_of(value.begin(), value.end(), [](unsigned char byte) {
        return byte >= 0x21U && byte <= 0x7EU;
    });
}

bool valid_origin(std::string_view origin) noexcept {
    if (origin.size() < 9 || origin.substr(0, 8) != "https://"
        || origin.find_first_of("?#\\\"' \t\r\n") != std::string_view::npos) return false;
    const auto host = origin.substr(8);
    return !host.empty() && host.find('/') == std::string_view::npos;
}

#ifdef _WIN32

constexpr std::size_t kMaximumConfigurationBytes = 8'192;

void wipe(std::string& value) noexcept {
    if (!value.empty()) {
        auto* bytes = reinterpret_cast<volatile unsigned char*>(value.data());
        for (std::size_t index = 0; index < value.size(); ++index) bytes[index] = 0;
    }
    value.clear();
}

std::optional<std::filesystem::path> configuration_path() {
    std::array<wchar_t, 32'768> buffer{};
    const DWORD length = GetModuleFileNameW(
        nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (length == 0 || length >= buffer.size()) return std::nullopt;
    return std::filesystem::path(std::wstring(buffer.data(), length)).parent_path()
        / L"commercial-license-config.json";
}

class StringJSON final {
public:
    explicit StringJSON(std::string_view input) : input_(input) {}

    bool parse() {
        if (input_.empty() || input_.size() > kMaximumConfigurationBytes) return false;
        skip_space();
        if (!take('{')) return false;
        skip_space();
        if (take('}')) return position_ == input_.size();
        while (position_ < input_.size()) {
            auto key = string();
            if (!key) return false;
            skip_space();
            if (!take(':')) return false;
            skip_space();
            std::optional<std::string> value;
            if (input_.substr(position_, 4) == "null") {
                position_ += 4;
            } else {
                value = string();
                if (!value) return false;
            }
            if (!fields_.emplace(std::move(*key), std::move(value)).second) return false;
            skip_space();
            if (take('}')) return position_ == input_.size();
            if (!take(',')) return false;
            skip_space();
        }
        return false;
    }

    [[nodiscard]] const std::optional<std::string>* field(std::string_view key) const noexcept {
        const auto found = fields_.find(std::string(key));
        return found == fields_.end() ? nullptr : &found->second;
    }

    [[nodiscard]] bool exact(std::initializer_list<std::string_view> keys) const {
        if (fields_.size() != keys.size()) return false;
        return std::all_of(keys.begin(), keys.end(), [this](std::string_view key) {
            return field(key) != nullptr;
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
        std::string result;
        while (position_ < input_.size()) {
            const unsigned char value = static_cast<unsigned char>(input_[position_++]);
            if (value == '"') return result;
            if (value == '\\' || value < 0x20U) return std::nullopt;
            result.push_back(static_cast<char>(value));
            if (result.size() > kMaximumConfigurationBytes) return std::nullopt;
        }
        return std::nullopt;
    }

    std::string_view input_;
    std::size_t position_ = 0;
    std::map<std::string, std::optional<std::string>> fields_;
};

std::optional<WindowsCommercialServiceConfiguration> parse_configuration(
    std::string_view json
) {
    StringJSON object(json);
    if (!object.parse() || !object.exact({
            "contract", "environment", "serviceOrigin", "issuer", "audience",
            "verificationKeySEC1Base64URL"})) return std::nullopt;
    const auto* contract = object.field("contract");
    const auto* environment = object.field("environment");
    const auto* origin = object.field("serviceOrigin");
    const auto* issuer = object.field("issuer");
    const auto* audience = object.field("audience");
    const auto* encodedKey = object.field("verificationKeySEC1Base64URL");
    if (!contract || !environment || !origin || !issuer || !audience || !encodedKey
        || !*contract || **contract != "superconnect.windows-commercial-license-config.v1"
        || !*environment || (**environment != "STAGING" && **environment != "PRODUCTION")
        || !*origin || !valid_origin(**origin) || !*issuer
        || !valid_opaque(**issuer, 256) || !*audience
        || **audience != kWindowsCommercialAudience || !*encodedKey) return std::nullopt;
    const auto key = windows_base64url_decode(**encodedKey, 65);
    if (!key || key->front() != 0x04 || (**environment == "PRODUCTION"
        && ((*issuer).value().find("example") != std::string::npos
            || (*origin).value().find("example") != std::string::npos))) return std::nullopt;
    return WindowsCommercialServiceConfiguration{
        **origin, **issuer, **audience, std::move(*key)
    };
}

std::optional<std::string> read_configuration_file(const std::filesystem::path& path) {
    std::error_code error;
    if (!std::filesystem::is_regular_file(path, error) || error
        || std::filesystem::is_symlink(path, error) || error) return std::nullopt;
    const auto size = std::filesystem::file_size(path, error);
    if (error || size == 0 || size > kMaximumConfigurationBytes) return std::nullopt;
    std::ifstream input(path, std::ios::binary);
    if (!input) return std::nullopt;
    std::string value(static_cast<std::size_t>(size), '\0');
    input.read(value.data(), static_cast<std::streamsize>(value.size()));
    if (!input.good() && !input.eof()) {
        wipe(value);
        return std::nullopt;
    }
    return value;
}

#endif

}  // namespace

bool WindowsCommercialServiceConfiguration::configured() const noexcept {
    return valid_origin(serviceOrigin) && valid_opaque(issuer, 256)
        && audience == kWindowsCommercialAudience && verificationKeySEC1.size() == 65
        && verificationKeySEC1.front() == 0x04;
}

WindowsCommercialServiceConfiguration windows_commercial_service_configuration() {
#ifdef _WIN32
    const auto path = configuration_path();
    if (!path) return {};
    auto json = read_configuration_file(*path);
    if (!json) return {};
    const auto result = parse_configuration(*json);
    wipe(*json);
    return result.value_or(WindowsCommercialServiceConfiguration{});
#else
    return {};
#endif
}

}  // namespace superconnect
