#include "SourceVideoEncoder.h"

#include <algorithm>
#include <cstring>
#include <utility>

#include <multimedia/player_framework/native_avcodec_base.h>
#include <multimedia/player_framework/native_avformat.h>

namespace superconnect {
namespace {

constexpr std::size_t kMaxPendingFrames = 3;
constexpr std::size_t kMaxFrameBytes = 64U * 1024U * 1024U;

void WipeRawFrame(std::vector<uint8_t>& bytes) {
    volatile uint8_t* cursor = bytes.data();
    for (std::size_t index = 0; index < bytes.size(); ++index) cursor[index] = 0;
    bytes.clear();
}

void OnError(OH_AVCodec* codec, int32_t errorCode, void* context) {
    static_cast<SourceVideoEncoder*>(context)->onError(codec, errorCode);
}
void OnStreamChanged(OH_AVCodec*, OH_AVFormat*, void*) {}
void OnNeedInput(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* context) {
    static_cast<SourceVideoEncoder*>(context)->onNeedInputBuffer(codec, index, buffer);
}
void OnOutput(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* context) {
    static_cast<SourceVideoEncoder*>(context)->onNewOutputBuffer(codec, index, buffer);
}

} // namespace

SourceVideoEncoder::~SourceVideoEncoder() { stop(); }

bool SourceVideoEncoder::start(int32_t width, int32_t height, uint64_t generation,
                               EncodedCallback callback, void* context) {
    if (width <= 0 || height <= 0 || generation == 0 || callback == nullptr) return false;
    OH_AVCodec* local = OH_VideoEncoder_CreateByMime(OH_AVCODEC_MIMETYPE_VIDEO_AVC);
    if (local == nullptr) return false;
    auto fail = [&local]() -> bool {
        OH_VideoEncoder_Destroy(local);
        return false;
    };
    OH_AVCodecCallback callbacks{
        &OnError, &OnStreamChanged, &OnNeedInput, &OnOutput,
    };
    if (OH_VideoEncoder_RegisterCallback(local, callbacks, this) != AV_ERR_OK) return fail();
    OH_AVFormat* format = OH_AVFormat_CreateVideoFormat(
        OH_AVCODEC_MIMETYPE_VIDEO_AVC, width, height);
    if (format == nullptr) return fail();
    const bool formatOk = OH_AVFormat_SetIntValue(format, OH_MD_KEY_PIXEL_FORMAT, AV_PIXEL_FORMAT_RGBA) &&
        OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, 60.0) &&
        OH_AVFormat_SetLongValue(format, OH_MD_KEY_BITRATE, 8 * 1000 * 1000) &&
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_MAX_INPUT_SIZE,
                                static_cast<int32_t>(std::min<std::size_t>(kMaxFrameBytes, 0x7fffffff)));
    const int32_t configured = formatOk ? OH_VideoEncoder_Configure(local, format) : AV_ERR_INVALID_VAL;
    OH_AVFormat_Destroy(format);
    if (configured != AV_ERR_OK || OH_VideoEncoder_Prepare(local) != AV_ERR_OK || !calls_.open(generation)) return fail();
    {
        std::lock_guard<std::mutex> lock(mutex_);
        codec_ = local;
        width_ = width;
        height_ = height;
        generation_ = generation;
        callback_ = callback;
        context_ = context;
        started_ = true;
        feedInProgress_ = false;
        freeInputs_.clear();
        pending_.clear();
        accessUnit_.reset();
    }
    int32_t started = AV_ERR_UNKNOWN;
    {
        auto call = calls_.enter(generation);
        if (call) started = OH_VideoEncoder_Start(local);
    }
    if (started == AV_ERR_OK) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec_ == local && started_ && generation_ == generation) return true;
    }
    stop();
    return false;
}

void SourceVideoEncoder::stop() {
    OH_AVCodec* local = nullptr;
    std::deque<RawFrame> abandoned;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        local = codec_;
        codec_ = nullptr;
        started_ = false;
        generation_ = 0;
        callback_ = nullptr;
        context_ = nullptr;
        feedInProgress_ = false;
        abandoned.swap(pending_);
        freeInputs_.clear();
        accessUnit_.reset();
    }
    // A synchronous output callback can run inside Start or PushInputBuffer.
    // Detach first, then drain all native calls before destroying their slots.
    calls_.drain();
    for (RawFrame& frame : abandoned) WipeRawFrame(frame.bytes);
    if (local != nullptr) { OH_VideoEncoder_Stop(local); OH_VideoEncoder_Destroy(local); }
}

bool SourceVideoEncoder::requestKeyframe() {
    uint64_t generation = 0;
    OH_AVCodec* codec = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!started_ || codec_ == nullptr) return false;
        codec = codec_; generation = generation_;
    }
    auto call = calls_.enter(generation);
    if (!call) return false;
    OH_AVFormat* format = OH_AVFormat_Create();
    if (format == nullptr) return false;
    const bool set = OH_AVFormat_SetIntValue(format, OH_MD_KEY_REQUEST_I_FRAME, 1);
    const int32_t result = set ? OH_VideoEncoder_SetParameter(codec, format) : AV_ERR_INVALID_VAL;
    OH_AVFormat_Destroy(format);
    return result == AV_ERR_OK;
}

bool SourceVideoEncoder::submit(std::vector<uint8_t>&& rgba, int64_t ptsUs) {
    if (rgba.empty() || rgba.size() > kMaxFrameBytes) {
        WipeRawFrame(rgba);
        return false;
    }
    RawFrame frame;
    frame.bytes = std::move(rgba);
    frame.ptsUs = ptsUs;
    std::vector<uint8_t> evicted;
    bool accepted = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (started_ && codec_ != nullptr) {
            if (pending_.size() >= kMaxPendingFrames) {
                evicted = std::move(pending_.front().bytes);
                pending_.pop_front();
            }
            pending_.push_back(std::move(frame));
            accepted = true;
        }
    }
    WipeRawFrame(evicted);
    if (!accepted) { WipeRawFrame(frame.bytes); return false; }
    return feed();
}

void SourceVideoEncoder::onNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_ || !started_ || buffer == nullptr) return;
        freeInputs_.push_back({index, buffer});
    }
    static_cast<void>(feed());
}

bool SourceVideoEncoder::feed() {
    uint64_t generation = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!started_) return false;
        if (feedInProgress_) return true;
        feedInProgress_ = true;
        generation = generation_;
    }
    auto call = calls_.enter(generation);
    if (!call) return false;
    bool result = true;
    EncodedCallback failureCallback = nullptr;
    void* failureContext = nullptr;
    uint64_t failureGeneration = 0;
    int32_t failureCode = 0;
    while (true) {
        OH_AVCodec* codec = nullptr;
        InputSlot slot{};
        RawFrame frame;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (!started_ || generation_ != generation || !codec_ || freeInputs_.empty() || pending_.empty()) {
                // Drop ownership in the same critical section as the empty observation.
                // A concurrent input slot or frame can now reliably take the next turn.
                if (generation_ == generation) feedInProgress_ = false;
                break;
            }
            codec = codec_;
            slot = freeInputs_.front(); freeInputs_.pop_front();
            frame = std::move(pending_.front()); pending_.pop_front();
        }
        int32_t pushed = AV_ERR_INVALID_STATE;
        uint8_t* destination = OH_AVBuffer_GetAddr(slot.buffer);
        const int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
        bool usable = destination != nullptr && capacity >= 0 &&
            frame.bytes.size() <= static_cast<std::size_t>(capacity);
        if (usable) {
            std::memcpy(destination, frame.bytes.data(), frame.bytes.size());
            OH_AVCodecBufferAttr attr{frame.ptsUs, static_cast<int32_t>(frame.bytes.size()), 0,
                                      AVCODEC_BUFFER_FLAGS_NONE};
            usable = OH_AVBuffer_SetBufferAttr(slot.buffer, &attr) == AV_ERR_OK;
            if (usable) pushed = OH_VideoEncoder_PushInputBuffer(codec, slot.index);
        }
        WipeRawFrame(frame.bytes);
        if (!usable || pushed != AV_ERR_OK) {
            std::lock_guard<std::mutex> lock(mutex_);
            if (codec == codec_ && started_ && generation == generation_) {
                feedInProgress_ = false;
                started_ = false;
                failureCallback = callback_;
                failureContext = context_;
                failureGeneration = generation_;
                failureCode = usable ? pushed : AV_ERR_INVALID_VAL;
            }
            result = false;
            break;
        }
    }
    if (failureCallback != nullptr) {
        failureCallback(nullptr, 0, 0, false, failureGeneration, failureCode, failureContext);
    }
    return result;
}

void SourceVideoEncoder::onNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    using Result = SourceAvcAccessUnit::Result;
    uint64_t generation = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!codec || codec != codec_ || !started_) return;
        generation = generation_;
    }
    auto call = calls_.enter(generation);
    if (!call) return;
    Result result = Result::Invalid;
    OH_AVCodecBufferAttr attr{};
    bool keyframe = false;
    std::vector<uint8_t> annex;
    if (buffer && OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0) {
        const int32_t capacity = OH_AVBuffer_GetCapacity(buffer);
        const uint8_t* address = OH_AVBuffer_GetAddr(buffer);
        if (capacity >= 0 && address && attr.offset >= 0 && attr.offset <= capacity &&
            attr.size <= capacity - attr.offset) {
            keyframe = (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0;
            const bool config = (attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) != 0;
            std::lock_guard<std::mutex> lock(mutex_);
            if (codec == codec_ && started_ && generation == generation_) {
                try {
                    result = accessUnit_.annexB(address + attr.offset, static_cast<std::size_t>(attr.size),
                                                config, keyframe, annex);
                } catch (const std::bad_alloc&) {
                    result = Result::Invalid;
                }
            }
        }
    }
    const int32_t released = OH_VideoEncoder_FreeOutputBuffer(codec, index);
    if (released != AV_ERR_OK || result == Result::Invalid) {
        onError(codec, released != AV_ERR_OK ? released : AV_ERR_INVALID_VAL, generation);
        return;
    }
    if (result != Result::Frame) return;
    EncodedCallback callback = nullptr;
    void* context = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_ || !started_ || generation != generation_) return;
        callback = callback_; context = context_;
    }
    if (callback != nullptr && !annex.empty()) {
        callback(annex.data(), annex.size(), attr.pts, keyframe, generation, 0, context);
    }
}

void SourceVideoEncoder::onError(OH_AVCodec* codec, int32_t errorCode, uint64_t expectedGeneration) {
    EncodedCallback callback = nullptr;
    void* context = nullptr;
    uint64_t generation = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_ || !started_ || (expectedGeneration && expectedGeneration != generation_)) return;
        callback = callback_; context = context_; generation = generation_; started_ = false;
    }
    if (callback != nullptr) callback(nullptr, 0, 0, false, generation, errorCode, context);
}

} // namespace superconnect
