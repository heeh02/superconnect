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
    if (configured != AV_ERR_OK || OH_VideoEncoder_Prepare(local) != AV_ERR_OK) return fail();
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
        codecData_.clear();
    }
    int32_t started = AV_ERR_UNKNOWN;
    {
        std::lock_guard<std::mutex> apiLock(codecApiMutex_);
        started = OH_VideoEncoder_Start(local);
    }
    if (started == AV_ERR_OK) return true;
    stop();
    return false;
}

void SourceVideoEncoder::stop() {
    OH_AVCodec* local = nullptr;
    std::lock_guard<std::mutex> apiLock(codecApiMutex_);
    {
        std::lock_guard<std::mutex> lock(mutex_);
        local = codec_;
        codec_ = nullptr;
        started_ = false;
        generation_ = 0;
        callback_ = nullptr;
        context_ = nullptr;
        feedInProgress_ = false;
        clearPendingLocked();
        codecData_.clear();
    }
    if (local != nullptr) { OH_VideoEncoder_Stop(local); OH_VideoEncoder_Destroy(local); }
}

bool SourceVideoEncoder::requestKeyframe() {
    std::lock_guard<std::mutex> apiLock(codecApiMutex_);
    OH_AVCodec* codec = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!started_ || codec_ == nullptr) return false;
        codec = codec_;
    }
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
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (feedInProgress_) return true;
        feedInProgress_ = true;
    }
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
            if (!started_ || codec_ == nullptr || freeInputs_.empty() || pending_.empty()) break;
            codec = codec_;
            slot = freeInputs_.front(); freeInputs_.pop_front();
            frame = std::move(pending_.front()); pending_.pop_front();
        }
        int32_t pushed = AV_ERR_INVALID_STATE;
        bool usable = true;
        {
            std::lock_guard<std::mutex> apiLock(codecApiMutex_);
            {
                std::lock_guard<std::mutex> lock(mutex_);
                usable = codec == codec_ && started_;
            }
            if (usable) {
                uint8_t* destination = OH_AVBuffer_GetAddr(slot.buffer);
                const int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
                if (destination == nullptr || capacity < 0 ||
                    frame.bytes.size() > static_cast<std::size_t>(capacity)) {
                    usable = false;
                } else {
                    std::memcpy(destination, frame.bytes.data(), frame.bytes.size());
                    OH_AVCodecBufferAttr attr{frame.ptsUs, static_cast<int32_t>(frame.bytes.size()), 0,
                                              AVCODEC_BUFFER_FLAGS_NONE};
                    if (OH_AVBuffer_SetBufferAttr(slot.buffer, &attr) != AV_ERR_OK) usable = false;
                    if (usable) pushed = OH_VideoEncoder_PushInputBuffer(codec, slot.index);
                }
            }
        }
        WipeRawFrame(frame.bytes);
        if (!usable || pushed != AV_ERR_OK) {
            std::lock_guard<std::mutex> lock(mutex_);
            if (codec == codec_ && started_) {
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
    {
        std::lock_guard<std::mutex> lock(mutex_);
        feedInProgress_ = false;
    }
    if (failureCallback != nullptr) {
        failureCallback(nullptr, 0, 0, false, failureGeneration, failureCode, failureContext);
    }
    return result;
}

void SourceVideoEncoder::onNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    std::vector<uint8_t> bytes;
    std::vector<uint8_t> combined;
    int64_t ptsUs = 0;
    uint64_t generation = 0;
    bool keyframe = false;
    bool release = false;
    {
        std::lock_guard<std::mutex> apiLock(codecApiMutex_);
        OH_AVCodecBufferAttr attr{};
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (codec == codec_ && started_ && buffer != nullptr) {
                release = true;
                if (OH_AVBuffer_GetBufferAttr(buffer, &attr) == AV_ERR_OK && attr.size > 0) {
                    const int32_t capacity = OH_AVBuffer_GetCapacity(buffer);
                    const uint8_t* address = OH_AVBuffer_GetAddr(buffer);
                    if (capacity >= 0 && address != nullptr && attr.offset >= 0 && attr.offset <= capacity &&
                        attr.size <= capacity - attr.offset && static_cast<std::size_t>(attr.size) <= kMaxFrameBytes) {
                        bytes.assign(address + attr.offset, address + attr.offset + attr.size);
                        ptsUs = attr.pts; generation = generation_;
                        keyframe = (attr.flags & AVCODEC_BUFFER_FLAGS_SYNC_FRAME) != 0;
                        if ((attr.flags & AVCODEC_BUFFER_FLAGS_CODEC_DATA) != 0) {
                            std::vector<uint8_t> encoded;
                            if (annexB(bytes, &encoded)) codecData_ = std::move(encoded);
                            bytes.clear();
                        } else if (keyframe && !codecData_.empty()) {
                            combined.reserve(codecData_.size() + bytes.size());
                            combined.insert(combined.end(), codecData_.begin(), codecData_.end());
                            combined.insert(combined.end(), bytes.begin(), bytes.end());
                            bytes.swap(combined); codecData_.clear();
                        }
                    }
                }
            }
        }
        if (release) OH_VideoEncoder_FreeOutputBuffer(codec, index);
    }
    if (bytes.empty()) return;
    std::vector<uint8_t> annex;
    if (!annexB(bytes, &annex)) return;
    EncodedCallback callback = nullptr;
    void* context = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        callback = callback_; context = context_;
    }
    if (callback != nullptr && !annex.empty()) {
        callback(annex.data(), annex.size(), ptsUs, keyframe, generation, 0, context);
    }
}

void SourceVideoEncoder::onError(OH_AVCodec* codec, int32_t errorCode) {
    EncodedCallback callback = nullptr;
    void* context = nullptr;
    uint64_t generation = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_ || !started_) return;
        callback = callback_; context = context_; generation = generation_; started_ = false;
    }
    if (callback != nullptr) callback(nullptr, 0, 0, false, generation, errorCode, context);
}

void SourceVideoEncoder::clearPendingLocked() {
    for (RawFrame& frame : pending_) WipeRawFrame(frame.bytes);
    pending_.clear(); freeInputs_.clear();
}

bool SourceVideoEncoder::annexB(const std::vector<uint8_t>& input,
                                std::vector<uint8_t>* output) {
    if (output == nullptr || input.empty()) return false;
    const bool start3 = input.size() >= 3 && input[0] == 0 && input[1] == 0 && input[2] == 1;
    const bool start4 = input.size() >= 4 && input[0] == 0 && input[1] == 0 &&
        input[2] == 0 && input[3] == 1;
    if (start3 || start4) { *output = input; return true; }
    std::size_t offset = 0;
    output->clear();
    while (offset + 4 <= input.size()) {
        const uint32_t length = (static_cast<uint32_t>(input[offset]) << 24) |
            (static_cast<uint32_t>(input[offset + 1]) << 16) |
            (static_cast<uint32_t>(input[offset + 2]) << 8) | input[offset + 3];
        offset += 4;
        if (length == 0 || length > input.size() - offset) { output->clear(); return false; }
        output->insert(output->end(), {0, 0, 0, 1});
        output->insert(output->end(), input.begin() + static_cast<std::ptrdiff_t>(offset),
                       input.begin() + static_cast<std::ptrdiff_t>(offset + length));
        offset += length;
    }
    return offset == input.size() && !output->empty();
}

} // namespace superconnect
