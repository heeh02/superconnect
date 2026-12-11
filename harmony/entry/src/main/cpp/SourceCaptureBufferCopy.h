#pragma once

#include <cstddef>
#include <cstdint>
#include <vector>

struct OH_NativeBuffer;

namespace superconnect {

struct SourceCaptureBufferCopyResult {
    std::vector<uint8_t> bytes;
    int32_t errorCode = 0;
};

/** Map, validate and copy one exact RGBA capture buffer; the caller releases the capture buffer. */
SourceCaptureBufferCopyResult CopySourceCaptureRgba(
    OH_NativeBuffer* buffer,
    int32_t fence,
    int32_t expectedWidth,
    int32_t expectedHeight,
    std::size_t maximumBytes,
    int32_t invalidLayoutError
);

} // namespace superconnect
