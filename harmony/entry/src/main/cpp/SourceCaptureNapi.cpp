#include "SourceCaptureNapi.h"
#include "SourceCaptureBufferCopy.h"
#include "SourceCaptureNapiEvents.h"
#include "SourceVideoEncoder.h"
#include <multimedia/player_framework/native_avbuffer.h>
#include <multimedia/player_framework/native_avbuffer_info.h>
#include <multimedia/player_framework/native_avscreen_capture.h>
#include <napi/native_api.h>
#include <algorithm>
#include <atomic>
#include <cstdint>
#include <deque>
#include <mutex>
#include <new>
#include <string>
#include <thread>
#include <utility>
#include <vector>
namespace {
constexpr int32_t kSourceCaptureBusy = -1000;
constexpr int32_t kSourceCaptureInvalid = -1001;
constexpr int32_t kSourceCaptureCallbackUnavailable = -1002;
constexpr std::size_t kMaxQueuedEvents = 8;
constexpr std::size_t kMaxEncodedSampleBytes = 16U * 1024U * 1024U;
constexpr std::size_t kMaxRawSampleBytes = 64U * 1024U * 1024U;
class SourceCaptureOwner;
std::atomic<SourceCaptureOwner*> g_activeOwner{nullptr};
using EventKind = superconnect::SourceCaptureEventKind;
using Event = superconnect::SourceCaptureEventData;
const char* StateName(OH_AVScreenCaptureStateCode state) {
    switch (state) {
        case OH_SCREEN_CAPTURE_STATE_STARTED: return "started";
        case OH_SCREEN_CAPTURE_STATE_CANCELED: return "canceled";
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER: return "stopped";
        case OH_SCREEN_CAPTURE_STATE_INTERRUPTED_BY_OTHER: return "interrupted";
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_CALL: return "stopped_by_call";
        case OH_SCREEN_CAPTURE_STATE_MIC_UNAVAILABLE: return "mic_unavailable";
        case OH_SCREEN_CAPTURE_STATE_MIC_MUTED_BY_USER: return "mic_muted";
        case OH_SCREEN_CAPTURE_STATE_MIC_UNMUTED_BY_USER: return "mic_unmuted";
        case OH_SCREEN_CAPTURE_STATE_ENTER_PRIVATE_SCENE: return "private_scene";
        case OH_SCREEN_CAPTURE_STATE_EXIT_PRIVATE_SCENE: return "private_scene_ended";
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER_SWITCHES: return "stopped_by_user_switches";
        default: return "unknown";
    }
}
bool IsTerminalState(OH_AVScreenCaptureStateCode state) {
    switch (state) {
        case OH_SCREEN_CAPTURE_STATE_CANCELED:
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER:
        case OH_SCREEN_CAPTURE_STATE_INTERRUPTED_BY_OTHER:
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_CALL:
        case OH_SCREEN_CAPTURE_STATE_STOPPED_BY_USER_SWITCHES:
            return true;
        default:
            return false;
    }
}
class SourceCaptureOwner final {
public:
    int32_t start(napi_env env, napi_value callback, int32_t width, int32_t height,
                  uint64_t generation) {
        if (width < 176 || width > 4096 || height < 144 || height > 4096) {
            return kSourceCaptureInvalid;
        }
        if (generation == 0) return kSourceCaptureInvalid;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture_ != nullptr || tearingDown_ || shuttingDown_) return kSourceCaptureBusy;
        }
        napi_valuetype type;
        if (napi_typeof(env, callback, &type) != napi_ok || type != napi_function) {
            return kSourceCaptureCallbackUnavailable;
        }
        if (!ensureThreadsafeCallback(env, callback)) return kSourceCaptureCallbackUnavailable;
        if (!encoder_.start(width, height, generation, &OnEncoded, this)) {
            return AV_SCREEN_CAPTURE_ERR_OPERATE_NOT_PERMIT;
        }
        OH_AVScreenCapture* capture = OH_AVScreenCapture_Create();
        if (capture == nullptr) { encoder_.stop(); return AV_SCREEN_CAPTURE_ERR_NO_MEMORY; }
        OH_AVScreenCaptureConfig config{};
        config.captureMode = OH_CAPTURE_HOME_SCREEN;
        config.dataType = OH_ORIGINAL_STREAM;
        config.videoInfo.videoCapInfo.videoFrameWidth = width;
        config.videoInfo.videoCapInfo.videoFrameHeight = height;
        config.videoInfo.videoCapInfo.videoSource = OH_VIDEO_SOURCE_SURFACE_RGBA;
        config.audioInfo.micCapInfo.audioSource = OH_SOURCE_INVALID;
        config.audioInfo.innerCapInfo.audioSource = OH_SOURCE_INVALID;
        OH_AVScreenCaptureCallback captureCallbacks{};
        captureCallbacks.onVideoBufferAvailable = &OnVideoAvailable;
        if (OH_AVScreenCapture_SetCallback(capture, captureCallbacks) !=
                AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_SetStateCallback(capture, &OnState, this) !=
                AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_SetErrorCallback(capture, &OnError, this) !=
                AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_SetSelectionCallback(capture, &OnSelection, this) !=
                AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_Init(capture, config) != AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_SetMicrophoneEnabled(capture, false) != AV_SCREEN_CAPTURE_ERR_OK ||
            OH_AVScreenCapture_SetPickerMode(capture, OH_CAPTURE_PICKER_MODE_SCREEN_ONLY) !=
                AV_SCREEN_CAPTURE_ERR_OK) {
            OH_AVScreenCapture_Release(capture);
            encoder_.stop();
            return AV_SCREEN_CAPTURE_ERR_OPERATE_NOT_PERMIT;
        }
        {
            std::lock_guard<std::mutex> lock(mutex_);
            capture_ = capture;
            width_ = width;
            height_ = height;
            generation_ = generation;
            started_ = false;
            stopScheduled_ = false;
            g_activeOwner.store(this);
        }
        QueueState("awaiting_picker", 0, 0);
        OH_AVSCREEN_CAPTURE_ErrCode picker;
        {
            std::lock_guard<std::mutex> captureApiLock(captureApiMutex_);
            picker = OH_AVScreenCapture_PresentPicker(capture);
        }
        if (picker != AV_SCREEN_CAPTURE_ERR_OK) {
            StopCapture(capture, false);
            QueueState("error", picker, picker, true);
        }
        return picker;
    }
    int32_t stop() {
        OH_AVScreenCapture* capture = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            capture = capture_;
        }
        if (capture == nullptr) return AV_SCREEN_CAPTURE_ERR_OK;
        const int32_t result = StopCapture(capture, true);
        return result;
    }
    bool requestKeyframe() { return encoder_.requestKeyframe(); }
    void shutdown() {
        OH_AVScreenCapture* capture = nullptr;
        napi_threadsafe_function callback = nullptr;
        napi_ref callbackRef = nullptr;
        napi_env callbackEnv = nullptr;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            shuttingDown_ = true;
            capture = capture_;
            capture_ = nullptr;
            started_ = false;
            stopScheduled_ = false;
            wakeQueued_ = false;
            events_.clear();
            g_activeOwner.store(nullptr);
            callback = threadsafeCallback_;
            threadsafeCallback_ = nullptr;
            callbackRef = callbackRef_;
            callbackRef_ = nullptr;
            callbackEnv = callbackEnv_;
            callbackEnv_ = nullptr;
        }
        if (capture != nullptr) {
            std::lock_guard<std::mutex> captureApiLock(captureApiMutex_);
            static_cast<void>(OH_AVScreenCapture_StopScreenCapture(capture));
            static_cast<void>(OH_AVScreenCapture_Release(capture));
        }
        encoder_.stop();
        if (callback != nullptr) {
            static_cast<void>(napi_release_threadsafe_function(callback, napi_tsfn_abort));
        }
        if (callbackRef != nullptr && callbackEnv != nullptr) {
            static_cast<void>(napi_delete_reference(callbackEnv, callbackRef));
        }
    }
private:
    bool ensureThreadsafeCallback(napi_env env, napi_value callback) {
        // One native module owns one callback/TSFN for the environment. A stop/restart reuses the
        // callback only when it is the identical JS function; replacing it would race queued native
        // samples and make ownership of callback delivery ambiguous.
        std::lock_guard<std::mutex> lock(mutex_);
        if (threadsafeCallback_ != nullptr) {
            napi_value registered = nullptr;
            bool same = false;
            if (callbackRef_ == nullptr ||
                napi_get_reference_value(env, callbackRef_, &registered) != napi_ok ||
                napi_strict_equals(env, registered, callback, &same) != napi_ok) {
                return false;
            }
            return same;
        }
        napi_value name = nullptr;
        if (napi_create_string_utf8(env, "scSourceCapture", NAPI_AUTO_LENGTH, &name) != napi_ok) {
            return false;
        }
        napi_threadsafe_function next = nullptr;
        if (napi_create_threadsafe_function(env, callback, nullptr, name, 1, 1, nullptr, nullptr,
                                            this, &CallJs, &next) != napi_ok) {
            return false;
        }
        napi_ref reference = nullptr;
        if (napi_create_reference(env, callback, 1, &reference) != napi_ok) {
            static_cast<void>(napi_release_threadsafe_function(next, napi_tsfn_abort));
            return false;
        }
        callbackEnv_ = env;
        callbackRef_ = reference;
        threadsafeCallback_ = next;
        return true;
    }
    void QueueState(const char* state, int32_t stateCode, int32_t errorCode, bool terminal = false) {
        Event event;
        event.kind = EventKind::State;
        event.terminal = terminal;
        event.stateCode = stateCode;
        event.errorCode = errorCode;
        event.state = state;
        Queue(std::move(event));
    }
    void Queue(Event event) {
        std::lock_guard<std::mutex> lock(mutex_);
        if (threadsafeCallback_ == nullptr || shuttingDown_) return;
        if (event.generation == 0) event.generation = generation_;
        if (!PushEventLocked(std::move(event))) return;
        if (wakeQueued_) return;
        wakeQueued_ = napi_call_threadsafe_function(
            threadsafeCallback_, nullptr, napi_tsfn_nonblocking) == napi_ok;
    }

    bool PushEventLocked(Event event) {
        if (events_.size() >= kMaxQueuedEvents) {
            auto evictable = std::find_if(events_.begin(), events_.end(), [&event](const Event& item) {
                return item.kind == EventKind::Video || (!item.terminal && event.terminal);
            });
            if (evictable == events_.end()) {
                if (!event.terminal) return false;
                events_.pop_front();
            } else {
                events_.erase(evictable);
            }
        }
        events_.push_back(std::move(event));
        return true;
    }
    int32_t StopCapture(OH_AVScreenCapture* expected, bool notify) {
        OH_AVScreenCapture* capture = nullptr;
        bool wasStarted = false;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture_ == nullptr || (expected != nullptr && capture_ != expected)) return 0;
            capture = capture_;
            wasStarted = started_;
            capture_ = nullptr;
            started_ = false;
            tearingDown_ = true;
        }
        int32_t result = AV_SCREEN_CAPTURE_ERR_OK;
        std::lock_guard<std::mutex> captureApiLock(captureApiMutex_);
        if (wasStarted) result = OH_AVScreenCapture_StopScreenCapture(capture);
        const int32_t release = OH_AVScreenCapture_Release(capture);
        g_activeOwner.store(nullptr);
        encoder_.stop();
        if (result == AV_SCREEN_CAPTURE_ERR_OK) result = release;
        if (notify) QueueState("stopped", 0, result, true);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            stopScheduled_ = false;
            tearingDown_ = false;
        }
        return result;
    }
    void ScheduleStop(OH_AVScreenCapture* capture) {
        bool launch = false;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture != nullptr && capture_ == capture && !stopScheduled_ && !tearingDown_) {
                stopScheduled_ = true;
                tearingDown_ = true;
                launch = true;
            }
        }
        if (launch) {
            // Keep terminal SDK teardown out of the callback stack; the owner is process lifetime,
            // so this worker cannot outlive the object it references.
            std::thread([this, capture]() { static_cast<void>(StopCapture(capture, true)); }).detach();
        }
    }
    void HandleSelection(OH_AVScreenCapture* capture, OH_AVScreenCapture_UserSelectionInfo*, void*) {
        bool shouldStart = false;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture_ == capture && !started_ && !shuttingDown_) {
                started_ = true;
                shouldStart = true;
            }
        }
        if (!shouldStart) return;
        std::lock_guard<std::mutex> captureApiLock(captureApiMutex_);
        OH_AVSCREEN_CAPTURE_ErrCode result = OH_AVScreenCapture_StartScreenCapture(capture);
        const bool captureStarted = result == AV_SCREEN_CAPTURE_ERR_OK;
        if (result == AV_SCREEN_CAPTURE_ERR_OK) {
            // Keep captured content upright across normal phone/tablet rotation. The encoder and
            // negotiated canvas remain fixed; this OS effect rotates pixels within that canvas.
            result = OH_AVScreenCapture_SetCanvasRotation(capture, true);
        }
        if (result != AV_SCREEN_CAPTURE_ERR_OK) {
            // When canvas rotation fails the capture itself is already running. Preserve started_
            // so StopCapture performs StopScreenCapture before Release; only a failed start may
            // clear it and skip the stop call.
            if (!captureStarted) {
                std::lock_guard<std::mutex> lock(mutex_);
                if (capture_ == capture) started_ = false;
            }
            QueueState("error", result, result, true);
            ScheduleStop(capture);
        }
    }
    void HandleState(OH_AVScreenCapture* capture, OH_AVScreenCaptureStateCode state, void*) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture_ != capture || shuttingDown_) return;
        }
        QueueState(StateName(state), static_cast<int32_t>(state), 0, IsTerminalState(state));
        if (IsTerminalState(state)) ScheduleStop(capture);
    }
    void HandleError(OH_AVScreenCapture* capture, int32_t errorCode, void*) {
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture_ != capture || shuttingDown_) return;
        }
        QueueState("error", 0, errorCode, true);
        ScheduleStop(capture);
    }
    void HandleVideoAvailable(OH_AVScreenCapture* capture, bool ready) {
        if (!ready) return;
        std::lock_guard<std::mutex> captureApiLock(captureApiMutex_);
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture != capture_ || !started_ || shuttingDown_) return;
        }
        superconnect::SourceCaptureBufferCopyResult copy;
        int64_t ptsUs = 0;
        uint64_t generation = 0;
        int32_t fence = -1;
        OH_Rect region{};
        OH_NativeBuffer* native = OH_AVScreenCapture_AcquireVideoBuffer(
            capture, &fence, &ptsUs, &region);
        if (native == nullptr) return;
        {
            std::lock_guard<std::mutex> lock(mutex_);
            if (capture != capture_ || !started_ || shuttingDown_) {
                OH_AVScreenCapture_ReleaseVideoBuffer(capture); return;
            }
            generation = generation_;
            copy = superconnect::CopySourceCaptureRgba(
                native, fence, width_, height_, kMaxRawSampleBytes, kSourceCaptureInvalid);
        }
        OH_AVScreenCapture_ReleaseVideoBuffer(capture);
        if (copy.errorCode != 0) {
            HandleEncoded(nullptr, 0, ptsUs, false, generation, copy.errorCode);
            return;
        }
        if (!copy.bytes.empty()) static_cast<void>(encoder_.submit(std::move(copy.bytes), ptsUs));
    }
    void HandleEncoded(const uint8_t* bytes, std::size_t size, int64_t ptsUs,
                       bool keyframe, uint64_t generation, int32_t errorCode = 0) {
        Event event;
        event.generation = generation;
        if (bytes == nullptr || size == 0) {
            event.state = "error"; event.errorCode = errorCode; event.terminal = true;
            Queue(std::move(event));
            OH_AVScreenCapture* capture = nullptr;
            { std::lock_guard<std::mutex> lock(mutex_); capture = capture_; }
            if (capture != nullptr) ScheduleStop(capture);
            return;
        }
        event.kind = EventKind::Video; event.bytes.assign(bytes, bytes + size);
        event.ptsUs = ptsUs; event.keyframe = keyframe; event.width = width_; event.height = height_;
        Queue(std::move(event));
    }
    static void OnSelection(OH_AVScreenCapture* capture, OH_AVScreenCapture_UserSelectionInfo* selection,
                            void* userData) {
        static_cast<SourceCaptureOwner*>(userData)->HandleSelection(capture, selection, userData);
    }
    static void OnState(OH_AVScreenCapture* capture, OH_AVScreenCaptureStateCode state, void* userData) {
        static_cast<SourceCaptureOwner*>(userData)->HandleState(capture, state, userData);
    }
    static void OnError(OH_AVScreenCapture* capture, int32_t errorCode, void* userData) {
        static_cast<SourceCaptureOwner*>(userData)->HandleError(capture, errorCode, userData);
    }
    static void OnVideoAvailable(OH_AVScreenCapture* capture, bool ready) {
        SourceCaptureOwner* owner = g_activeOwner.load();
        if (owner != nullptr) owner->HandleVideoAvailable(capture, ready);
    }
    static void OnEncoded(const uint8_t* bytes, std::size_t size, int64_t ptsUs,
                          bool keyframe, uint64_t generation, int32_t errorCode, void* context) {
        auto* owner = static_cast<SourceCaptureOwner*>(context);
        if (owner != nullptr) owner->HandleEncoded(bytes, size, ptsUs, keyframe, generation, errorCode);
    }
    static void CallJs(napi_env env, napi_value callback, void* context, void*) {
        auto* owner = static_cast<SourceCaptureOwner*>(context);
        if (owner == nullptr) return;
        std::deque<Event> events;
        {
            std::lock_guard<std::mutex> lock(owner->mutex_);
            owner->wakeQueued_ = false;
            events.swap(owner->events_);
        }
        if (env == nullptr || callback == nullptr) return;
        napi_value undefined = nullptr;
        if (napi_get_undefined(env, &undefined) != napi_ok) return;
        for (const Event& event : events) {
            napi_value object = nullptr;
            if (napi_create_object(env, &object) != napi_ok) continue;
            if (superconnect::EmitSourceCaptureEvent(env, object, event)) {
                static_cast<void>(napi_call_function(env, undefined, callback, 1, &object, nullptr));
            }
        }
    }
    std::mutex mutex_;
    std::mutex captureApiMutex_;
    OH_AVScreenCapture* capture_ = nullptr;
    napi_threadsafe_function threadsafeCallback_ = nullptr;
    napi_env callbackEnv_ = nullptr;
    napi_ref callbackRef_ = nullptr;
    std::deque<Event> events_;
    int32_t width_ = 0;
    int32_t height_ = 0;
    uint64_t generation_ = 0;
    bool started_ = false;
    bool stopScheduled_ = false;
    bool tearingDown_ = false;
    bool wakeQueued_ = false;
    bool shuttingDown_ = false;
    superconnect::SourceVideoEncoder encoder_;
};

SourceCaptureOwner g_owner;

napi_value StartSourceCapture(napi_env env, napi_callback_info info) {
    size_t argc = 4;
    napi_value args[4] = {nullptr, nullptr, nullptr, nullptr};
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc != 4) {
        napi_throw_error(env, nullptr, "startSourceCapture requires width, height, generation, and callback");
        return nullptr;
    }
    int32_t width = 0;
    int32_t height = 0;
    int64_t generation = 0;
    if (napi_get_value_int32(env, args[0], &width) != napi_ok ||
        napi_get_value_int32(env, args[1], &height) != napi_ok ||
        napi_get_value_int64(env, args[2], &generation) != napi_ok || generation <= 0) {
        napi_throw_error(env, nullptr, "invalid source capture dimensions");
        return nullptr;
    }
    const int32_t result = g_owner.start(env, args[3], width, height,
                                         static_cast<uint64_t>(generation));
    napi_value output = nullptr;
    napi_create_int32(env, result, &output);
    return output;
}

napi_value StopSourceCapture(napi_env env, napi_callback_info /*info*/) {
    const int32_t result = g_owner.stop();
    napi_value output = nullptr;
    napi_create_int32(env, result, &output);
    return output;
}

void CleanupSourceCapture(void* data) {
    static_cast<SourceCaptureOwner*>(data)->shutdown();
}

} // namespace

extern "C" bool sc_harmony_source_capture_request_keyframe_v1(void) {
    return g_owner.requestKeyframe();
}

namespace superconnect {

void RegisterSourceCaptureNapi(napi_env env, napi_value exports) {
    napi_add_env_cleanup_hook(env, &CleanupSourceCapture, &g_owner);
    napi_property_descriptor descriptors[] = {
        {"startSourceCapture", nullptr, StartSourceCapture, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"stopSourceCapture", nullptr, StopSourceCapture, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(descriptors) / sizeof(descriptors[0]), descriptors);
    RegisterSourceKeyframeNapi(env, exports);
}

} // namespace superconnect
