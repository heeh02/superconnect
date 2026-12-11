#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <optional>

namespace superconnect {

inline constexpr std::size_t kInputRecordSize = 44;

enum class InputType : std::uint8_t {
    touchDown = 0,
    touchMove = 1,
    touchUp = 2,
    hover = 3,
    keyDown = 4,
    keyUp = 5,
    scroll = 6,
    zoom = 7,
};

enum class InputTool : std::uint8_t {
    finger = 0,
    pen = 1,
    eraser = 2,
    mouse = 3,
};

struct InputEvent {
    InputType type = InputType::hover;
    InputTool tool = InputTool::mouse;
    std::uint8_t buttons = 0;
    std::uint8_t flags = 0;
    std::uint64_t timestampMs = 0;
    float x = 0;
    float y = 0;
    float pressure = 0;
    float tiltX = 0;
    float tiltY = 0;
    float scrollX = 0;
    float scrollY = 0;
    std::uint16_t keyCode = 0;
    std::uint16_t pointerId = 0;

};

std::optional<std::array<std::uint8_t, kInputRecordSize>> encode_input(
    const InputEvent& event
) noexcept;
bool is_replaceable_input(const InputEvent& event) noexcept;

}  // namespace superconnect
