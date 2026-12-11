#include "win/windows_video_pipeline.hpp"

#ifdef _WIN32
namespace superconnect {

bool WindowsVideoPipeline::input_geometry_current(std::uint64_t session, int width, int height) {
    return input_geometry_revision(session, width, height) != 0;
}

std::uint64_t WindowsVideoPipeline::input_geometry_revision(std::uint64_t session, int width, int height) {
    std::scoped_lock lock(mutex_);
    RECT client{};
    GetClientRect(window_, &client);
    const bool valid = !stopped_ && !pendingResize_ && requestedConfig_ && session == requestedGeneration_
        && requestedConfig_->width == width && requestedConfig_->height == height
        && presentedGeometryGeneration_ != 0 && presentedGeometryGeneration_ == requestedProgressGeneration_
        && presentedClientWidth_ == client.right && presentedClientHeight_ == client.bottom;
    return valid ? presentedGeometryGeneration_ : 0;
}

}  // namespace superconnect
#endif
