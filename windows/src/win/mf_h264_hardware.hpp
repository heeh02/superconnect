#pragma once

#ifdef _WIN32
#include "win/mf_h264_source_encoder.hpp"
#include <memory>
#include <stop_token>

namespace superconnect {

// The source runtime deliberately feeds only one frame at a time. Hardware
// is eligible only when a single input yields a single matching access unit.
class MfH264HardwareEncoder final {
public:
    enum class Result { software, encoded };
    MfH264HardwareEncoder();
    ~MfH264HardwareEncoder();
    void reset(const MfH264SourceEncoderConfig& config);
    Result try_encode(ID3D11Texture2D* texture, bool forceKeyframe, std::stop_token stop,
                      MfH264EncodedFrame& result);
    bool stop() noexcept;
    bool was_active() const noexcept;
private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace superconnect
#endif
