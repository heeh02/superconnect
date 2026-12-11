#pragma once

#include "presentation/receiver_layout.hpp"

namespace superconnect {

// VideoConfig describes already-oriented, top-left visible pixels. No inferred crop or rotation.
// Renderer destination and input hit testing must consume this exact integer rectangle.
[[nodiscard]] ReceiverUiRect receiver_content_rect(
    int videoWidth, int videoHeight, int clientWidth, int clientHeight) noexcept;

}  // namespace superconnect
