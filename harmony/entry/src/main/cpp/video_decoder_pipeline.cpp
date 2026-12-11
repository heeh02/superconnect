#include "video_decoder.h"

#include <algorithm>
#include <chrono>
#include <cstring>

#include "CoreReceiverProgressActiveBridge.h"

namespace superconnect {

static int64_t MonotonicUs() {
    return std::chrono::duration_cast<std::chrono::microseconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

PushAccessUnitResult VideoDecoder::pushAccessUnit(
    const uint8_t* data,
    size_t size,
    bool isKeyframe,
    uint32_t sourceFrameId
) {
    if (data == nullptr || size == 0) return PushAccessUnitResult::InputFailure;
    int notifyReason = 0;
    PushAccessUnitResult admissionResult = PushAccessUnitResult::Accepted;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        const DecoderPendingBudget budget = PendingBudgetForMode(lowLatency_);
        const bool backlogExceeded = !isKeyframe && !fatalLifecycle_.requiresAnchor()
            && (pending_.size() >= budget.maxPending
                || (!pending_.empty() && MonotonicUs() - pending_.front().pts > budget.maxAgeUs));
        const PushAccessUnitAdmission admission = DecidePushAccessUnit(
            codec_ != nullptr && fatalLifecycle_.acceptsSubmissions(),
            fatalLifecycle_.requiresAnchor(),
            isKeyframe,
            backlogExceeded
        );
        admissionResult = admission.result;
        if (admission.clearPending) pending_.clear();
        if (admission.notifyNeedKeyframe) {
            backlogResyncs_ += 1;
            notifyReason = static_cast<int>(DecoderNeedKeyframeReason::Backlog);
            fatalLifecycle_.dependencyLost(fatalLifecycle_.generation());
        }
        if (admission.enqueue) {
            Packet packet;
            packet.bytes.assign(data, data + size);
            packet.keyframe = isKeyframe;
            lastPtsUs_ = std::max(MonotonicUs(), lastPtsUs_ + 1);
            packet.pts = lastPtsUs_;
            packet.sourceFrameId = sourceFrameId;
            packet.receiverProgressGeneration = receiverProgressGeneration_;
            pending_.push_back(std::move(packet));
            if (isKeyframe) {
                static_cast<void>(fatalLifecycle_.anchorAccepted(fatalLifecycle_.generation()));
            }
        }
    }
    if (notifyReason != 0) {
        fireDecoderEvent({
            static_cast<DecoderNeedKeyframeReason>(notifyReason),
            currentGeneration(),
            0,
            false,
        });
        return admissionResult;
    }
    if (admissionResult != PushAccessUnitResult::Accepted) return admissionResult;
    return feed();
}

void VideoDecoder::onNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_ || !fatalLifecycle_.acceptsSubmissions()) return;
        freeInputs_.push_back({index, buffer});
    }
    static_cast<void>(feed());
}

PushAccessUnitResult VideoDecoder::feed() {
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (feedInProgress_) return PushAccessUnitResult::Accepted;
        feedInProgress_ = true;
    }

    int notifyReason = 0;
    PushAccessUnitResult result = PushAccessUnitResult::Accepted;
    bool done = false;
    while (!done) {
        OH_AVCodec* codec = nullptr;
        std::uint64_t generation = 0;
        InputSlot slot{};
        Packet packet;
        std::uint32_t submittedProgressFrameId = 0;
        std::uint64_t submittedProgressGeneration = 0;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (codec_ == nullptr || !fatalLifecycle_.acceptsSubmissions()) {
                result = PushAccessUnitResult::DecoderNotReady;
                done = true;
            } else {
                const std::uint32_t maxDecodeInFlight =
                    PendingBudgetForMode(lowLatency_).maxDecodeInFlight;
                if (decodeInFlight_ >= maxDecodeInFlight || freeInputs_.empty() || pending_.empty()) {
                    done = true;
                } else {
                    codec = codec_;
                    generation = fatalLifecycle_.generation();
                    slot = freeInputs_.front();
                    freeInputs_.pop_front();
                    packet = std::move(pending_.front());
                    pending_.pop_front();
                }
            }
        }
        if (done) break;

        int32_t pushed = -1;
        bool inputUsable = true;
        {
            std::lock_guard<std::mutex> apiLock(codecApiMutex_);
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (codec_ != codec || fatalLifecycle_.generation() != generation
                    || !fatalLifecycle_.acceptsSubmissions()) {
                    inputUsable = false;
                }
            }
            if (inputUsable) {
                uint8_t* destination = OH_AVBuffer_GetAddr(slot.buffer);
                const int32_t capacity = OH_AVBuffer_GetCapacity(slot.buffer);
                if (destination == nullptr || capacity < static_cast<int32_t>(packet.bytes.size())) {
                    inputUsable = false;
                } else {
                    std::memcpy(destination, packet.bytes.data(), packet.bytes.size());
                    OH_AVCodecBufferAttr attributes;
                    attributes.offset = 0;
                    attributes.size = static_cast<int32_t>(packet.bytes.size());
                    attributes.pts = packet.pts;
                    attributes.flags = packet.keyframe
                        ? AVCODEC_BUFFER_FLAGS_SYNC_FRAME : AVCODEC_BUFFER_FLAGS_NONE;
                    OH_AVBuffer_SetBufferAttr(slot.buffer, &attributes);
                    pushed = OH_VideoDecoder_PushInputBuffer(codec, slot.index);
                }
            }
        }

        {
            std::lock_guard<std::mutex> lock(mutex_);
            const bool stillCurrent = codec_ == codec && fatalLifecycle_.generation() == generation;
            if (!stillCurrent) continue;
            if (!inputUsable || pushed != AV_ERR_OK) {
                bool alreadyQueued = false;
                for (const auto& queued : freeInputs_) {
                    if (queued.index == slot.index) {
                        alreadyQueued = true;
                        break;
                    }
                }
                if (!alreadyQueued) freeInputs_.push_front(slot);
                pending_.clear();
                fatalLifecycle_.dependencyLost(generation);
                notifyReason = static_cast<int>(DecoderNeedKeyframeReason::InputFailure);
                result = PushAccessUnitResult::InputFailure;
                done = true;
                continue;
            }
            decodeInFlight_ += 1;
            static_cast<void>(progress_.recordDecoderSubmitted(generation, packet.sourceFrameId));
            submittedFrameIds_[packet.pts] = {
                packet.sourceFrameId, packet.receiverProgressGeneration,
            };
            while (submittedFrameIds_.size() > 32u) submittedFrameIds_.erase(submittedFrameIds_.begin());
            submittedProgressFrameId = packet.sourceFrameId;
            submittedProgressGeneration = packet.receiverProgressGeneration;
        }
        if (submittedProgressGeneration != 0 && submittedProgressFrameId != 0) {
            static_cast<void>(receiver_progress::SharedReceiverProgressOwner().RecordDecoderStage(
                SC_RECEIVER_PROGRESS_EVENT_DECODER_SUBMIT, submittedProgressGeneration,
                submittedProgressFrameId));
        }
    }

    {
        std::lock_guard<std::mutex> lock(mutex_);
        feedInProgress_ = false;
    }
    if (notifyReason != 0) {
        fireDecoderEvent({
            static_cast<DecoderNeedKeyframeReason>(notifyReason),
            currentGeneration(),
            0,
            false,
        });
    }
    return result;
}

void VideoDecoder::onNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer) {
    std::lock_guard<std::mutex> apiLock(codecApiMutex_);
    OH_AVCodecBufferAttr attributes{};
    bool attributesValid = false;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_) return;
        if (fatalLifecycle_.acceptsSubmissions() && buffer != nullptr) {
            attributesValid = OH_AVBuffer_GetBufferAttr(buffer, &attributes) == AV_ERR_OK;
        }
    }

    bool releaseOnly = false;
    bool render = false;
    std::uint32_t outputFrameId = 0;
    std::uint64_t outputProgressGeneration = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_) return;
        if (!fatalLifecycle_.acceptsSubmissions()) {
            releaseOnly = true;
        } else {
            if (decodeInFlight_ > 0) decodeInFlight_ -= 1;
            bool stale = false;
            if (attributesValid && attributes.pts > 0) {
                auto mapping = submittedFrameIds_.find(attributes.pts);
                if (mapping != submittedFrameIds_.end()) {
                    outputFrameId = mapping->second.sourceFrameId;
                    outputProgressGeneration = mapping->second.receiverProgressGeneration;
                    submittedFrameIds_.erase(mapping);
                }
                stale = MonotonicUs() - attributes.pts > (lowLatency_ ? 50'000 : 75'000);
            }
            static_cast<void>(progress_.recordDecoderOutput(
                fatalLifecycle_.generation(), outputFrameId));
            if (stale) {
                staleOutputsDropped_ += 1;
            } else {
                render = true;
            }
        }
    }
    if (outputProgressGeneration != 0 && outputFrameId != 0) {
        static_cast<void>(receiver_progress::SharedReceiverProgressOwner().RecordDecoderStage(
            SC_RECEIVER_PROGRESS_EVENT_DECODER_OUTPUT, outputProgressGeneration, outputFrameId));
    }
    if (releaseOnly || !render) {
        OH_VideoDecoder_FreeOutputBuffer(codec, index);
    } else {
        const int32_t rendered = OH_VideoDecoder_RenderOutputBuffer(codec, index);
        if (rendered == AV_ERR_OK && outputFrameId != 0) {
            bool currentAfterRender = false;
            {
                std::lock_guard<std::mutex> lock(mutex_);
                if (codec == codec_ && fatalLifecycle_.acceptsSubmissions()) {
                    static_cast<void>(progress_.recordRenderCalled(
                        fatalLifecycle_.generation(), outputFrameId));
                    currentAfterRender = true;
                }
            }
            if (currentAfterRender) {
                static_cast<void>(receiver_progress::SharedReceiverProgressOwner().RecordDecoderStage(
                    SC_RECEIVER_PROGRESS_EVENT_RENDER_CALLED, outputProgressGeneration,
                    outputFrameId));
                // OH_AVCodec confirms the render submission, but Harmony exposes no trustworthy
                // per-frame scan-out proof here. Retire the bounded observation without fabricating
                // Presented; a future DisplaySync/surface proof can replace this terminal fact.
                static_cast<void>(receiver_progress::SharedReceiverProgressOwner().EndObservation(
                    outputProgressGeneration, outputFrameId));
            }
        }
    }
    static_cast<void>(feed());
}

void VideoDecoder::onError(OH_AVCodec* codec, int32_t errorCode) {
    DecoderEvent event{};
    bool notify = false;
    std::uint64_t progressGeneration = 0;
    {
        std::lock_guard<std::mutex> lock(mutex_);
        if (codec != codec_) return;
        const std::uint64_t generation = fatalLifecycle_.generation();
        notify = fatalLifecycle_.fatalObserved(generation);
        progressGeneration = receiverProgressGeneration_;
        pending_.clear();
        event = {
            DecoderNeedKeyframeReason::FatalCodecError,
            generation,
            errorCode,
            true,
        };
    }
    if (notify) {
        static_cast<void>(receiver_progress::SharedReceiverProgressOwner().RecordFatal(
            SC_RECEIVER_PROGRESS_FATAL_DECODER, progressGeneration));
        fireDecoderEvent(event);
    }
}

}  // namespace superconnect
