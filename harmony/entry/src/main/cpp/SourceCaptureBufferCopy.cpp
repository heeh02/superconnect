#include "SourceCaptureBufferCopy.h"

#include <cstring>
#include <unistd.h>

#include <native_buffer/native_buffer.h>

namespace superconnect {

SourceCaptureBufferCopyResult CopySourceCaptureRgba(
    OH_NativeBuffer* buffer,
    int32_t fence,
    int32_t expectedWidth,
    int32_t expectedHeight,
    std::size_t maximumBytes,
    int32_t invalidLayoutError
) {
    SourceCaptureBufferCopyResult result;
    if (buffer == nullptr || expectedWidth <= 0 || expectedHeight <= 0 || maximumBytes == 0) {
        if (fence >= 0) close(fence);
        result.errorCode = invalidLayoutError;
        return result;
    }
    void* mapped = nullptr;
    OH_NativeBuffer_Config config{};
    const int32_t mapResult = fence >= 0
        ? OH_NativeBuffer_MapWaitFence(buffer, fence, &mapped)
        : OH_NativeBuffer_MapAndGetConfig(buffer, &mapped, &config);
    if (mapResult == 0 && fence >= 0) OH_NativeBuffer_GetConfig(buffer, &config);
    const std::size_t rowBytes = static_cast<std::size_t>(expectedWidth) * 4U;
    const std::size_t stride = config.stride > 0
        ? static_cast<std::size_t>(config.stride) : rowBytes;
    const bool validLayout = mapResult == 0 && mapped != nullptr &&
        config.width == expectedWidth && config.height == expectedHeight &&
        config.format == NATIVEBUFFER_PIXEL_FMT_RGBA_8888 && stride >= rowBytes &&
        rowBytes <= maximumBytes / static_cast<std::size_t>(expectedHeight);
    if (validLayout) {
        result.bytes.resize(rowBytes * static_cast<std::size_t>(expectedHeight));
        for (int32_t y = 0; y < expectedHeight; ++y) {
            std::memcpy(result.bytes.data() + rowBytes * static_cast<std::size_t>(y),
                        static_cast<const uint8_t*>(mapped) + stride * static_cast<std::size_t>(y),
                        rowBytes);
        }
    } else {
        result.errorCode = mapResult == 0 ? invalidLayoutError : mapResult;
    }
    if (mapResult == 0) OH_NativeBuffer_Unmap(buffer);
    else if (fence >= 0) close(fence);
    return result;
}

} // namespace superconnect
