#include "core/input_codec.hpp"

#include "superconnect_core.h"

#include <cstddef>

namespace superconnect {
namespace {

static_assert(sizeof(ScInputEventV1) == 56, "Rust/C INPUT ABI size changed");
static_assert(kInputRecordSize == SC_INPUT_RECORD_V1_SIZE, "Rust/C INPUT wire size changed");
static_assert(offsetof(ScInputEventV1, timestamp_ms) == 16, "Rust/C INPUT timestamp offset changed");
static_assert(offsetof(ScInputEventV1, x) == 24, "Rust/C INPUT float offset changed");
static_assert(offsetof(ScInputEventV1, key_code) == 52, "Rust/C INPUT key offset changed");

ScInputEventV1 rust_event(const InputEvent& event) noexcept {
    return {
        .struct_size = sizeof(ScInputEventV1),
        .api_version = SC_API_VERSION_V1,
        .type = static_cast<std::uint8_t>(event.type),
        .tool = static_cast<std::uint8_t>(event.tool),
        .buttons = event.buttons,
        .flags = event.flags,
        .reserved = 0,
        .timestamp_ms = event.timestampMs,
        .x = event.x,
        .y = event.y,
        .pressure = event.pressure,
        .tilt_x = event.tiltX,
        .tilt_y = event.tiltY,
        .scroll_x = event.scrollX,
        .scroll_y = event.scrollY,
        .key_code = event.keyCode,
        .pointer_id = event.pointerId,
    };
}

}  // namespace

std::optional<std::array<std::uint8_t, kInputRecordSize>> encode_input(
    const InputEvent& event
) noexcept {
    std::array<std::uint8_t, kInputRecordSize> output{};
    const auto converted = rust_event(event);
    std::size_t needed = 0;
    if (sc_input_encode_v1(&converted, output.data(), output.size(), &needed) != SC_OK
        || needed != output.size()) return std::nullopt;
    return output;
}

bool is_replaceable_input(const InputEvent& event) noexcept {
    const auto converted = rust_event(event);
    std::uint8_t replaceable = 0;
    return sc_input_is_replaceable_v1(&converted, &replaceable) == SC_OK && replaceable == 1;
}

}  // namespace superconnect
