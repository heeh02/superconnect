#pragma once

#include <cstddef>
#include <cstdint>
#include <deque>
#include <mutex>
#include <vector>

#include <multimedia/player_framework/native_avcodec_videoencoder.h>

namespace superconnect {

/** Owns the public OH_VideoEncoder RGBA -> H.264 effect used by screen capture. */
class SourceVideoEncoder final {
public:
    using EncodedCallback = void (*)(const uint8_t*, std::size_t, int64_t, bool, uint64_t, int32_t, void*);

    SourceVideoEncoder() = default;
    ~SourceVideoEncoder();
    bool start(int32_t width, int32_t height, uint64_t generation,
               EncodedCallback callback, void* context);
    void stop();
    bool requestKeyframe();
    bool submit(std::vector<uint8_t>&& rgba, int64_t ptsUs);

    void onNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void onNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void onError(OH_AVCodec* codec, int32_t errorCode);

private:
    struct InputSlot { uint32_t index; OH_AVBuffer* buffer; };
    struct RawFrame { std::vector<uint8_t> bytes; int64_t ptsUs; };

    bool feed();
    void clearPendingLocked();
    static bool annexB(const std::vector<uint8_t>& input, std::vector<uint8_t>* output);

    OH_AVCodec* codec_ = nullptr;
    int32_t width_ = 0;
    int32_t height_ = 0;
    uint64_t generation_ = 0;
    EncodedCallback callback_ = nullptr;
    void* context_ = nullptr;
    bool started_ = false;
    bool feedInProgress_ = false;
    std::vector<uint8_t> codecData_;
    std::deque<InputSlot> freeInputs_;
    std::deque<RawFrame> pending_;
    std::mutex mutex_;
    std::mutex codecApiMutex_;
};

} // namespace superconnect
