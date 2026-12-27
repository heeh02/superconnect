#pragma once

#ifdef _WIN32

#include "win/mf_h264_source_encoder.hpp"
#include <mfapi.h>
#include <mfidl.h>
#include <algorithm>
#include <limits>
#include <optional>

namespace superconnect::software_h264 {
inline HRESULT set_video_type(
    IMFMediaType* type,
    REFGUID subtype,
    const MfH264SourceEncoderConfig& config
) {
    if (FAILED(type->SetGUID(MF_MT_MAJOR_TYPE, MFMediaType_Video))
        || FAILED(type->SetGUID(MF_MT_SUBTYPE, subtype))
        || FAILED(MFSetAttributeSize(type, MF_MT_FRAME_SIZE, config.width, config.height))
        || FAILED(MFSetAttributeRatio(
            type, MF_MT_FRAME_RATE, config.frameRateNumerator, config.frameRateDenominator))
        || FAILED(MFSetAttributeRatio(type, MF_MT_PIXEL_ASPECT_RATIO, 1, 1))
        || FAILED(type->SetUINT32(MF_MT_INTERLACE_MODE, MFVideoInterlace_Progressive))) {
        return E_FAIL;
    }
    return S_OK;
}

inline std::optional<DWORD> output_buffer_size(
    DWORD nativeSize,
    const MfH264SourceEncoderConfig& config
) {
    const std::size_t pixels = static_cast<std::size_t>(config.width)
        * static_cast<std::size_t>(config.height);
    if (pixels > (std::numeric_limits<std::size_t>::max() / 3) * 2) return std::nullopt;
    const std::size_t minimum = pixels * 3 / 2;
    if (minimum > std::numeric_limits<DWORD>::max()) return std::nullopt;
    return std::max(nativeSize, static_cast<DWORD>(minimum));
}

}  // namespace superconnect::software_h264
#endif
