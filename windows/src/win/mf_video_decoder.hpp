#pragma once

#ifdef _WIN32

#include "core/receiver_session.hpp"
#include "win/nv12_nominal_range.hpp"

#include <d3d11.h>
#include <mfidl.h>
#include <mftransform.h>
#include <wrl/client.h>

#include <cstdint>
#include <functional>
#include <map>
#include <optional>
#include <span>
#include <vector>

namespace superconnect {

struct DecoderFrameFact {
    std::uint64_t sessionGeneration = 0;
    std::uint64_t generation = 0;
    std::uint64_t sourceFrameId = 0;
    bool anchor = false;
    std::uint64_t streamEpoch = 0;
    std::uint64_t recoveryId = 0;
    // Updated at output, since a queued input can precede an MF stream change.
    Nv12NominalRange nominalRange = Nv12NominalRange::studio;
};

class MfVideoDecoder {
public:
    using TextureOutputCallback =
        std::function<bool(ID3D11Texture2D*, UINT subresourceIndex, const DecoderFrameFact&)>;
    using MemoryOutputCallback =
        std::function<bool(std::vector<std::uint8_t>, const DecoderFrameFact&)>;
    using FrameStageCallback = std::function<void(const DecoderFrameFact&)>;
    using OutputPathCallback =
        std::function<void(bool zeroCopy, const DecoderFrameFact&)>;

    MfVideoDecoder(
        TextureOutputCallback textureOutput,
        MemoryOutputCallback memoryOutput,
        FrameStageCallback decoderSubmit,
        FrameStageCallback decoderOutput,
        OutputPathCallback outputPath
    );
    ~MfVideoDecoder();

    bool configure(const VideoConfig& config, ID3D11Device* device);
    bool submit(
        std::span<const std::uint8_t> annexB,
        bool keyframe,
        const DecoderFrameFact& fact
    );
    void reset();

private:
    bool configure_dxgi(ID3D11Device* device);
    bool configure_media_types();
    void disable_dxgi();
    bool select_nv12_output();
    bool drain();
    Microsoft::WRL::ComPtr<IMFSample> make_output_sample() const;
    bool deliver_output(IMFSample* sample);
    bool copy_nv12(IMFSample* sample, const DecoderFrameFact& fact);
    void report_output_path(bool zeroCopy, const DecoderFrameFact& fact);

    TextureOutputCallback textureOutput_;
    MemoryOutputCallback memoryOutput_;
    FrameStageCallback decoderSubmit_;
    FrameStageCallback decoderOutput_;
    OutputPathCallback outputPath_;
    Microsoft::WRL::ComPtr<IMFTransform> decoder_;
    Microsoft::WRL::ComPtr<IMFDXGIDeviceManager> dxgiManager_;
    UINT dxgiResetToken_ = 0;
    int width_ = 0;
    int height_ = 0;
    UINT32 codedWidth_ = 0;
    UINT32 codedHeight_ = 0;
    LONG outputStride_ = 0;
    Nv12NominalRange outputRange_ = Nv12NominalRange::studio;
    LONGLONG nextTimestamp_ = 0;
    std::map<LONGLONG, DecoderFrameFact> pendingFrames_;
    bool mfStarted_ = false;
    std::optional<bool> lastOutputWasZeroCopy_;
};

}  // namespace superconnect

#endif
