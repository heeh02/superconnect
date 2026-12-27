#pragma once

#ifdef _WIN32

#include <d3d11.h>
#include <windows.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <memory>
#include <string>
#include <vector>

namespace superconnect {

struct MfH264EncoderReport {
    enum class Path { hardware, software, fallback, drainComplete, drainAborted };
    Path path;
    std::wstring name;
    LUID adapter;
    const char* stage;
    HRESULT status;
};

struct MfH264SourceEncoderConfig {
    int width = 0;
    int height = 0;
    // WGC monitor frames are already rendered in display orientation. This value is metadata
    // carried for generation/config validation; width and height remain the frame ContentSize.
    DXGI_MODE_ROTATION rotation = DXGI_MODE_ROTATION_IDENTITY;
    int frameRateNumerator = 60;
    int frameRateDenominator = 1;
    std::uint32_t bitrate = 8'000'000;
    bool preferHardware = false;
    std::function<void(const MfH264EncoderReport&)> onEncoderPath;
};

struct MfH264EncodedFrame {
    std::uint64_t generation = 0;
    std::uint64_t sourceFrameId = 0;
    std::int64_t timestamp100ns = 0;
    bool keyframe = false;
    std::vector<std::uint8_t> annexB;
};

/// Worker-owned H.264 encoder with a synchronous Microsoft fallback. Input textures are AddRef'd
/// into a bounded queue, copied to NV12 on that worker, and released before the next frame. This
/// adapter does not own authorization, protocol records or network output.
class MfH264SourceEncoder {
public:
    using OutputCallback = std::function<void(MfH264EncodedFrame)>;
    /// Posted at most once if a running worker fails. Setup and owner-initiated drain
    /// errors are reported synchronously by start() and stop_and_drain() respectively.
    using TerminalCallback = std::function<void(std::uint64_t generation)>;

    MfH264SourceEncoder();
    ~MfH264SourceEncoder();

    MfH264SourceEncoder(const MfH264SourceEncoder&) = delete;
    MfH264SourceEncoder& operator=(const MfH264SourceEncoder&) = delete;

    bool start(
        const MfH264SourceEncoderConfig& config,
        std::uint64_t generation,
        OutputCallback callback,
        TerminalCallback terminal = {}
    );
    bool submit_frame(
        ID3D11Texture2D* texture,
        std::uint64_t sourceFrameId,
        std::int64_t systemRelativeTime100ns,
        DXGI_MODE_ROTATION rotation
    );
    bool request_keyframe();
    /// Neither callback may stop or restart the encoder. Both run on the worker
    /// thread that the owner must join.
    bool stop_and_drain() noexcept;

private:
    struct Impl;
    std::unique_ptr<Impl> impl_;
};

}  // namespace superconnect

#endif
