#include "video_decoder.h"

#include <multimedia/player_framework/native_avformat.h>
#include <native_window/external_window.h>

#include "CoreReceiverProgressActiveBridge.h"

namespace superconnect {

// C trampolines required by OH_AVCodecCallback. The codec pointer is the generation tag used by
// member callbacks to reject late work after stop()->start().
static void OnErrorCb(OH_AVCodec* codec, int32_t errorCode, void* userData) {
    static_cast<VideoDecoder*>(userData)->onError(codec, errorCode);
}
static void OnStreamChangedCb(OH_AVCodec*, OH_AVFormat*, void*) {}
static void OnNeedInputBufferCb(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    static_cast<VideoDecoder*>(userData)->onNeedInputBuffer(codec, index, buffer);
}
static void OnNewOutputBufferCb(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer, void* userData) {
    static_cast<VideoDecoder*>(userData)->onNewOutputBuffer(codec, index, buffer);
}

VideoDecoder::~VideoDecoder() { stop(); }

bool VideoDecoder::start(OHNativeWindow* window, int32_t width, int32_t height, int32_t frameRate) {
    if (started_) return true;
    window_ = window;
    width_ = width;
    height_ = height;

    // Configure on a local pointer, then publish the fully prepared generation under the state lock.
    OH_AVCodec* local = OH_VideoDecoder_CreateByMime(codecMime_.c_str());
    if (local == nullptr) return false;
    auto fail = [&local]() -> bool {
        OH_VideoDecoder_Destroy(local);
        return false;
    };

    OH_AVCodecCallback callbacks;
    callbacks.onError = OnErrorCb;
    callbacks.onStreamChanged = OnStreamChangedCb;
    callbacks.onNeedInputBuffer = OnNeedInputBufferCb;
    callbacks.onNewOutputBuffer = OnNewOutputBufferCb;
    if (OH_VideoDecoder_RegisterCallback(local, callbacks, this) != AV_ERR_OK) return fail();

    // Some codec builds reject explicit pool caps, so Configure gets one compatibility retry without them.
    auto makeFormat = [&](bool capBuffers) -> OH_AVFormat* {
        OH_AVFormat* format = OH_AVFormat_Create();
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_WIDTH, width_);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_HEIGHT, height_);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_VIDEO_ENABLE_LOW_LATENCY, lowLatency_ ? 1 : 0);
        OH_AVFormat_SetIntValue(format, OH_MD_KEY_MAX_INPUT_SIZE, 16 * 1024 * 1024);
        if (frameRate > 0) {
            OH_AVFormat_SetDoubleValue(format, OH_MD_KEY_FRAME_RATE, static_cast<double>(frameRate));
        }
        if (hdr_) OH_AVFormat_SetIntValue(format, OH_MD_KEY_PROFILE, HEVC_PROFILE_MAIN_10);
        if (capBuffers) {
            OH_AVFormat_SetIntValue(format, OH_MD_MAX_OUTPUT_BUFFER_COUNT, lowLatency_ ? 3 : 6);
            OH_AVFormat_SetIntValue(format, OH_MD_MAX_INPUT_BUFFER_COUNT, 8);
        }
        return format;
    };
    OH_AVFormat* format = makeFormat(true);
    int32_t configureResult = OH_VideoDecoder_Configure(local, format);
    OH_AVFormat_Destroy(format);
    if (configureResult != AV_ERR_OK) {
        format = makeFormat(false);
        configureResult = OH_VideoDecoder_Configure(local, format);
        OH_AVFormat_Destroy(format);
        if (configureResult != AV_ERR_OK) return fail();
    }

    // HarmonyOS requires Configure before SetSurface.
    if (OH_VideoDecoder_SetSurface(local, window_) != AV_ERR_OK) return fail();
    if (hdr_ && window_ != nullptr) {
        OH_NativeWindow_SetColorSpace(window_, OH_COLORSPACE_BT2020_PQ_LIMIT);
    }
    if (OH_VideoDecoder_Prepare(local) != AV_ERR_OK) return fail();

    // Publish before Start: Start may synchronously offer the first input buffers.
    {
        std::lock_guard<std::mutex> lock(mutex_);
        codec_ = local;
        receiverProgressGeneration_ =
            receiver_progress::SharedReceiverProgressOwner().Generation();
        const std::uint64_t generation = fatalLifecycle_.decoderStarted();
        static_cast<void>(progress_.beginGeneration(generation));
        decodeInFlight_ = 0;
        staleOutputsDropped_ = 0;
        backlogResyncs_ = 0;
        submittedFrameIds_.clear();
        freeInputs_.clear();
        pending_.clear();
        feedInProgress_ = false;
        started_ = true;
    }
    int32_t startResult = -1;
    {
        std::lock_guard<std::mutex> apiLock(codecApiMutex_);
        startResult = OH_VideoDecoder_Start(local);
    }
    if (startResult != AV_ERR_OK) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            codec_ = nullptr;
            receiverProgressGeneration_ = 0;
            started_ = false;
            const std::uint64_t generation = fatalLifecycle_.generation();
            fatalLifecycle_.decoderStartFailed(generation);
            progress_.endGeneration(generation);
            decodeInFlight_ = 0;
            freeInputs_.clear();
            pending_.clear();
            feedInProgress_ = false;
        }
        return fail();
    }
    return true;
}

void VideoDecoder::stop() {
    OH_AVCodec* local = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        local = codec_;
        codec_ = nullptr;
        receiverProgressGeneration_ = 0;
        started_ = false;
        const std::uint64_t generation = fatalLifecycle_.generation();
        fatalLifecycle_.stopped();
        progress_.endGeneration(generation);
        decodeInFlight_ = 0;
        submittedFrameIds_.clear();
        freeInputs_.clear();
        pending_.clear();
    }
    if (local != nullptr) {
        std::lock_guard<std::mutex> apiLock(codecApiMutex_);
        OH_VideoDecoder_Stop(local);
        OH_VideoDecoder_Destroy(local);
    }
}

bool VideoDecoder::stopFatalGeneration(std::uint64_t expectedGeneration) {
    OH_AVCodec* local = nullptr;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (!fatalLifecycle_.beginRebuild(expectedGeneration)) return false;
        progress_.endGeneration(expectedGeneration);
        local = codec_;
        codec_ = nullptr;
        receiverProgressGeneration_ = 0;
        started_ = false;
        decodeInFlight_ = 0;
        submittedFrameIds_.clear();
        freeInputs_.clear();
        pending_.clear();
        feedInProgress_ = false;
    }
    if (local != nullptr) {
        std::lock_guard<std::mutex> apiLock(codecApiMutex_);
        OH_VideoDecoder_Stop(local);
        OH_VideoDecoder_Destroy(local);
    }
    return true;
}

}  // namespace superconnect
