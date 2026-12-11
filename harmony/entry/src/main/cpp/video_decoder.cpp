#include "video_decoder.h"

namespace superconnect {

void VideoDecoder::setCodec(const char* mime) {
    if (mime == nullptr || *mime == '\0') return;
    std::lock_guard<std::mutex> lock(mutex_);
    codecMime_ = mime;
}

void VideoDecoder::setHdr(bool on) {
    std::lock_guard<std::mutex> lock(mutex_);
    hdr_ = on;
}

void VideoDecoder::setLowLatency(bool on) {
    std::lock_guard<std::mutex> lock(mutex_);
    lowLatency_ = on;
}

bool VideoDecoder::isAwaitingKeyframe() {
    std::lock_guard<std::mutex> lock(mutex_);
    return fatalLifecycle_.requiresAnchor();
}

uint32_t VideoDecoder::lastSubmittedFrameId() {
    std::lock_guard<std::mutex> lock(mutex_);
    return progress_.snapshot().lastDecoderSubmittedFrameId;
}

uint32_t VideoDecoder::lastOutputFrameId() {
    std::lock_guard<std::mutex> lock(mutex_);
    return progress_.snapshot().lastDecoderOutputFrameId;
}

DecoderProgressSnapshot VideoDecoder::progressSnapshot() {
    std::lock_guard<std::mutex> lock(mutex_);
    return progress_.snapshot();
}

std::uint64_t VideoDecoder::currentGeneration() {
    std::lock_guard<std::mutex> lock(mutex_);
    return fatalLifecycle_.isCurrent(fatalLifecycle_.generation())
        ? fatalLifecycle_.generation()
        : 0;
}

bool VideoDecoder::isCurrentGeneration(std::uint64_t generation) {
    std::lock_guard<std::mutex> lock(mutex_);
    return fatalLifecycle_.isCurrent(generation);
}

void VideoDecoder::setNeedKeyframeCallback(NeedKeyframeCallback cb, void* ctx) {
    std::lock_guard<std::mutex> lock(mutex_);
    needKeyframeCb_ = cb;
    needKeyframeCtx_ = ctx;
}

void VideoDecoder::fireDecoderEvent(DecoderEvent event) {
    NeedKeyframeCallback cb;
    void* ctx;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        cb = needKeyframeCb_;
        ctx = needKeyframeCtx_;
    }
    if (cb != nullptr) cb(event, ctx);
}

}  // namespace superconnect
