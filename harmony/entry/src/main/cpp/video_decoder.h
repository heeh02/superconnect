// Superconnect native decoder/renderer — HarmonyOS NEXT (API 12+).
//
// Wraps OH_VideoDecoder in SURFACE mode for low-latency H.264 decode, rendering
// directly to the Surface bound to an ArkUI XComponent (OHNativeWindow). Input
// is Annex-B NAL access units fed from ArkTS via napi (see napi_init.cpp).
//
// NOTE: This targets the HarmonyOS NEXT native AVCodec API and must be built &
// verified in DevEco Studio (it cannot be compiled on the Mac host).
#ifndef SUPERCONNECT_VIDEO_DECODER_H
#define SUPERCONNECT_VIDEO_DECODER_H

#include <cstdint>
#include <deque>
#include <map>
#include <mutex>
#include <string>
#include <vector>

#include <multimedia/player_framework/native_avcodec_videodecoder.h>
#include <multimedia/player_framework/native_avcapability.h>
#include <multimedia/player_framework/native_avcodec_base.h>
#include <native_window/external_window.h>

#include "decoder_fatal_lifecycle.h"
#include "decoder_progress.h"
#include "video_submission_admission.h"

namespace superconnect {

// Why the decoder (re)armed its keyframe gate — surfaced to ArkTS so it can ask the Mac for an IDR
// WITH a cause. The Mac only treats NETWORK-loss reasons as congestion; decoder-local causes must
// not trigger its adaptive bitrate cut.
enum class DecoderNeedKeyframeReason : int {
    Backlog = 1,        // app-side AU backlog overflow → GOP abandoned (jitter/overload)
    InputFailure = 2,   // codec input buffer too small / PushInputBuffer failed
    FatalCodecError = 3, // codec onError callback; requires full codec-generation rebuild
};

struct DecoderEvent {
    DecoderNeedKeyframeReason reason;
    std::uint64_t decoderGeneration;
    std::int32_t errorCode;
    bool fatal;
};

class VideoDecoder {
public:
    // Fired (on an internal decoder thread) when the keyframe gate transitions into AWAITING while
    // the stream should be live — i.e. the decoder just abandoned a GOP the network never knew was
    // broken. The ArkTS side turns this into a request_keyframe(reason) over reliable TCP; without
    // it the picture could freeze until the next periodic IDR (up to 4s in UDP mode).
    using NeedKeyframeCallback = void (*)(DecoderEvent event, void* ctx);

    VideoDecoder() = default;
    ~VideoDecoder();

    // Bind to the XComponent's native window and start decoding at width×height.
    // frameRate > 0 sets OH_MD_KEY_FRAME_RATE on the Configure format (a scheduling hint so the
    // codec budgets per-frame work for the negotiated rate); 0 = leave unset (behavior unchanged).
    bool start(OHNativeWindow* window, int32_t width, int32_t height, int32_t frameRate = 0);
    void stop();
    // Control-thread-only fatal rebuild seam. A stale or already-consumed generation returns false and
    // leaves the current codec untouched; Stop/Destroy is never performed by the codec callback.
    bool stopFatalGeneration(std::uint64_t expectedGeneration);

    // Set the codec MIME (e.g. OH_AVCODEC_MIMETYPE_VIDEO_AVC/HEVC) before start().
    void setCodec(const char* mime);

    // Enable 10-bit HDR (HEVC Main10 + BT.2020 PQ) before start(). Off = SDR (default).
    void setHdr(bool on);

    // low-latency mode: keep the pending/decode windows bounded for freshness while retaining a small
    // callback-jitter bubble. Off (reliable TCP) uses a wider bounded allowance.
    void setLowLatency(bool on);

    // True while the picture is FROZEN waiting for a keyframe to resync (a backlog drop). The local-ink
    // overlay reads this to PAUSE its fade so ink doesn't vanish before the real ink reappears.
    bool isAwaitingKeyframe();

    // Feed one Annex-B access unit (may contain SPS/PPS + IDR). Thread-safe.
    // `sourceFrameId` is the Mac's FR120 frame identity (VideoFrameMeta; 0 = legacy/unknown). It is
    // carried through the codec via the buffer pts echo (a lookup map, NOT a FIFO assumption) so the
    // receiver can name which desktop state is actually on screen — and exposed via lastOutputFrameId.
    PushAccessUnitResult pushAccessUnit(
        const uint8_t* data,
        size_t size,
        bool isKeyframe,
        uint32_t sourceFrameId
    );

    // FR120 FrameIdentityV1: the frame identity of the last AU the app queued, and of the last AU the
    // codec OUTPUT (rendered or stale-dropped) — the two ends of the decoder's internal latency.
    uint32_t lastSubmittedFrameId();
    uint32_t lastOutputFrameId();
    DecoderProgressSnapshot progressSnapshot();
    std::uint64_t currentGeneration();
    bool isCurrentGeneration(std::uint64_t generation);

    // Register the need-IDR callback (once, before streaming; ctx is passed through untouched).
    void setNeedKeyframeCallback(NeedKeyframeCallback cb, void* ctx);

    // Codec callback plumbing (called from the decoder's worker threads). The OH_AVCodec* identifies
    // the codec instance the callback fired on — it is checked against codec_ under the lock, so a
    // LATE callback from a codec stop() already detached (its Stop/Destroy still in flight) is dropped
    // instead of feeding stale {index, OH_AVBuffer*} pairs into the NEW codec's queues (heap UAF).
    void onNeedInputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void onNewOutputBuffer(OH_AVCodec* codec, uint32_t index, OH_AVBuffer* buffer);
    void onError(OH_AVCodec* codec, int32_t errorCode);

private:
    struct InputSlot { uint32_t index; OH_AVBuffer* buffer; };
    struct Packet {
        std::vector<uint8_t> bytes;
        bool keyframe;
        // Tablet-local monotonic arrival time (µs), strictly increasing per AU. Two jobs: the output
        // staleness check (decoder queue age) AND the echo key that maps an output buffer back to its
        // AU's sourceFrameId — the codec echoes attr.pts on output, so the mapping is exact and makes
        // no ordering assumption.
        int64_t pts;
        uint32_t sourceFrameId;   // Mac FR120 identity (0 = legacy/unknown)
        std::uint64_t receiverProgressGeneration;
    };

    struct SubmittedFrameProgress {
        std::uint32_t sourceFrameId;
        std::uint64_t receiverProgressGeneration;
    };

    PushAccessUnitResult feed();  // match pending packets to available input slots
    void fireDecoderEvent(DecoderEvent event);  // invoke the ArkTS callback OUTSIDE the mutex

    OH_AVCodec* codec_ = nullptr;
    OHNativeWindow* window_ = nullptr;
    std::string codecMime_ = OH_AVCODEC_MIMETYPE_VIDEO_AVC;
    bool hdr_ = false;   // 10-bit HEVC Main10 + BT.2020 PQ when true
    bool lowLatency_ = false;   // low-latency mode: bounded 3-AU pending cap vs reliable 8-AU cap
    int32_t width_ = 0;
    int32_t height_ = 0;
    bool started_ = false;
    DecoderFatalLifecycle fatalLifecycle_;
    DecoderProgress progress_;
    // Bound when this codec generation starts. Never replace it with the progress owner's current
    // generation inside a callback: a late old-codec callback must remain stale after a Rust Reset.
    std::uint64_t receiverProgressGeneration_ = 0;
    uint32_t decodeInFlight_ = 0;
    uint64_t staleOutputsDropped_ = 0;
    uint64_t backlogResyncs_ = 0;
    int64_t lastPtsUs_ = 0;
    NeedKeyframeCallback needKeyframeCb_ = nullptr;
    void* needKeyframeCtx_ = nullptr;
    // pts → receiver identity for AUs handed to the codec (bounded; see feed()/output callback).
    std::map<int64_t, SubmittedFrameProgress> submittedFrameIds_;

    std::mutex mutex_;
    // State remains under mutex_, while calls into OH_AVCodec use this separate gate. This prevents
    // stop()/destroy from racing a callback's buffer operation without making the receiver lock wait
    // on codec scheduling or compositor work.
    std::mutex codecApiMutex_;
    bool feedInProgress_ = false;
    std::deque<InputSlot> freeInputs_;
    std::deque<Packet> pending_;
};

}  // namespace superconnect

#endif  // SUPERCONNECT_VIDEO_DECODER_H
