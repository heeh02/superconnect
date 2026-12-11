#include "presentation/receiver_content_geometry.hpp"

#include <algorithm>
#include <cstdint>

namespace superconnect {

ReceiverUiRect receiver_content_rect(
    int videoWidth, int videoHeight, int clientWidth, int clientHeight) noexcept {
    if (videoWidth <= 0 || videoHeight <= 0 || videoWidth > 16384 || videoHeight > 16384
        || clientWidth <= 0 || clientHeight <= 0) return {};
    int width = clientWidth;
    int height = clientHeight;
    if (static_cast<std::int64_t>(clientWidth) * videoHeight
        > static_cast<std::int64_t>(clientHeight) * videoWidth) {
        width = std::max(1, static_cast<int>(
            static_cast<std::int64_t>(clientHeight) * videoWidth / videoHeight));
    } else {
        height = std::max(1, static_cast<int>(
            static_cast<std::int64_t>(clientWidth) * videoHeight / videoWidth));
    }
    return {(clientWidth - width) / 2, (clientHeight - height) / 2, width, height};
}

}  // namespace superconnect
