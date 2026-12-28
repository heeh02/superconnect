#pragma once

#ifdef _WIN32
#include <mfapi.h>

namespace superconnect {

enum class Nv12NominalRange { studio, full, driverDefault };

// Windows' MF and D3D11 values for studio and full are reversed. Never cast
// between them. An absent/unknown H.264 tag uses this receiver's SDR policy,
// not a claim that every untagged source actually emits studio-range video.
[[nodiscard]] constexpr Nv12NominalRange h264_nv12_range(UINT32 mfRange) noexcept {
    switch (mfRange) {
    case MFNominalRange_0_255: return Nv12NominalRange::full;
    case MFNominalRange_16_235:
    case MFNominalRange_Unknown: return Nv12NominalRange::studio;
    default: return Nv12NominalRange::driverDefault; // No matching D3D11 range.
    }
}

// Prefer the transform's current output. Some transforms omit optional
// attributes there, so consult the accepted type from this selection too.
[[nodiscard]] inline Nv12NominalRange nv12_media_range(
    IMFMediaType& accepted, IMFMediaType* current = nullptr
) noexcept {
    UINT32 range = MFNominalRange_Unknown;
    if (current && SUCCEEDED(current->GetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, &range))
        && range != MFNominalRange_Unknown) return h264_nv12_range(range);
    if (FAILED(accepted.GetUINT32(MF_MT_VIDEO_NOMINAL_RANGE, &range))) {
        range = MFNominalRange_Unknown;
    }
    return h264_nv12_range(range);
}

}  // namespace superconnect
#endif
