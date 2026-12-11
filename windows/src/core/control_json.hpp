#pragma once

#include <cstddef>
#include <cstdint>
#include <optional>
#include <string>
#include <string_view>

namespace superconnect::control_json {

std::optional<std::string> string(std::string_view json, std::string_view key);
std::optional<std::string> object(std::string_view json, std::string_view key);
std::optional<std::size_t> member_count(std::string_view json, std::string_view key);
std::optional<std::int64_t> integer(std::string_view json, std::string_view key);
std::optional<bool> boolean(std::string_view json, std::string_view key);
std::string escape(std::string_view value);

}  // namespace superconnect::control_json
