#include "DecoderEventNapi.h"

#include <cstdint>
#include <mutex>
#include <new>

#include "decoder_event_generation.h"
#include "video_decoder.h"

namespace {

struct DecoderEventPayload {
    uint64_t bridgeGeneration;
    uint64_t decoderGeneration;
    int reason;
    int32_t errorCode;
    bool fatal;
};

struct DecoderEventWake {
    uint64_t bridgeGeneration;
};

struct DecoderEventBridge {
    // Protects the TSFN pointer through the complete nonblocking enqueue call. Clearing/replacing the
    // callback cannot release the TSFN until an in-flight decoder callback leaves this critical section.
    std::mutex mutex;
    napi_threadsafe_function tsfn = nullptr;
    superconnect::DecoderEventGeneration generation;
    // One fixed coalescing slot prevents a fatal event being lost behind an already-queued backlog
    // notification. Fatal replaces recoverable; recoverable can never replace fatal.
    bool deliveryQueued = false;
    uint64_t queuedBridgeGeneration = 0;
    bool hasPending = false;
    DecoderEventPayload pending{};
};

DecoderEventBridge g_bridge;
superconnect::VideoDecoder* g_decoder = nullptr;

// Called from an internal decoder thread. It only coalesces a fact and schedules one nonblocking JS wake.
void DecoderEventTrampoline(superconnect::DecoderEvent event, void* ctx) {
    auto* bridge = static_cast<DecoderEventBridge*>(ctx);
    if (bridge == nullptr) return;
    std::lock_guard<std::mutex> lock(bridge->mutex);
    if (bridge->tsfn == nullptr || !bridge->generation.enabled()) return;
    const DecoderEventPayload incoming{
        bridge->generation.current(),
        event.decoderGeneration,
        static_cast<int>(event.reason),
        event.errorCode,
        event.fatal,
    };
    if (!bridge->hasPending || incoming.fatal || !bridge->pending.fatal) {
        bridge->pending = incoming;
        bridge->hasPending = true;
    }
    if (bridge->deliveryQueued) return;
    auto* wake = new (std::nothrow) DecoderEventWake{bridge->generation.current()};
    if (wake == nullptr) return;
    if (napi_call_threadsafe_function(bridge->tsfn, wake, napi_tsfn_nonblocking) == napi_ok) {
        bridge->deliveryQueued = true;
        bridge->queuedBridgeGeneration = wake->bridgeGeneration;
    } else {
        delete wake;
    }
}

void DecoderEventCallJs(napi_env env, napi_value jsCallback, void* ctx, void* data) {
    auto* bridge = static_cast<DecoderEventBridge*>(ctx);
    auto* wake = static_cast<DecoderEventWake*>(data);
    DecoderEventPayload payload{};
    bool hasPayload = false;
    if (bridge != nullptr && wake != nullptr) {
        std::lock_guard<std::mutex> lock(bridge->mutex);
        // An old TSFN may drain after a new registration. It cannot consume or clear the new event.
        if (bridge->generation.accepts(wake->bridgeGeneration)
            && bridge->deliveryQueued
            && bridge->queuedBridgeGeneration == wake->bridgeGeneration) {
            bridge->deliveryQueued = false;
            bridge->queuedBridgeGeneration = 0;
        }
        if (bridge->hasPending
            && bridge->pending.bridgeGeneration == wake->bridgeGeneration
            && bridge->generation.accepts(wake->bridgeGeneration)) {
            payload = bridge->pending;
            bridge->hasPending = false;
            hasPayload = true;
        }
    }
    const bool currentDecoder = hasPayload && g_decoder != nullptr
        && g_decoder->isCurrentGeneration(payload.decoderGeneration);
    if (currentDecoder && env != nullptr && jsCallback != nullptr) {
        napi_value event = nullptr;
        napi_create_object(env, &event);
        napi_value value = nullptr;
        napi_create_int32(env, payload.reason, &value);
        napi_set_named_property(env, event, "reason", value);
        napi_create_double(env, static_cast<double>(payload.decoderGeneration), &value);
        napi_set_named_property(env, event, "decoderGeneration", value);
        napi_create_int32(env, payload.errorCode, &value);
        napi_set_named_property(env, event, "errorCode", value);
        napi_get_boolean(env, payload.fatal, &value);
        napi_set_named_property(env, event, "fatal", value);
        napi_value undefined = nullptr;
        napi_get_undefined(env, &undefined);
        napi_call_function(env, undefined, jsCallback, 1, &event, nullptr);
    }
    delete wake;
}

void ClearDecoderEventCallback() {
    if (g_decoder != nullptr) g_decoder->setNeedKeyframeCallback(nullptr, nullptr);
    napi_threadsafe_function old = nullptr;
    {
        std::lock_guard<std::mutex> lock(g_bridge.mutex);
        g_bridge.generation.deactivate();
        g_bridge.deliveryQueued = false;
        g_bridge.queuedBridgeGeneration = 0;
        g_bridge.hasPending = false;
        old = g_bridge.tsfn;
        g_bridge.tsfn = nullptr;
    }
    if (old != nullptr) napi_release_threadsafe_function(old, napi_tsfn_release);
}

napi_value SetDecoderEventCallback(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    ClearDecoderEventCallback();
    napi_valuetype type;
    if (argc < 1 || args[0] == nullptr || napi_typeof(env, args[0], &type) != napi_ok
        || type != napi_function || g_decoder == nullptr) {
        return nullptr;
    }
    napi_value name = nullptr;
    napi_create_string_utf8(env, "scDecoderEvent", NAPI_AUTO_LENGTH, &name);
    napi_threadsafe_function next = nullptr;
    if (napi_create_threadsafe_function(env, args[0], nullptr, name, 0, 1, nullptr,
                                        nullptr, &g_bridge, DecoderEventCallJs, &next) == napi_ok) {
        {
            std::lock_guard<std::mutex> lock(g_bridge.mutex);
            g_bridge.tsfn = next;
            static_cast<void>(g_bridge.generation.activate());
        }
        g_decoder->setNeedKeyframeCallback(DecoderEventTrampoline, &g_bridge);
    }
    return nullptr;
}

napi_value DecoderStats(napi_env env, napi_callback_info /*info*/) {
    napi_value object = nullptr;
    napi_create_object(env, &object);
    if (g_decoder == nullptr) return object;
    napi_value value = nullptr;
    const superconnect::DecoderProgressSnapshot progress = g_decoder->progressSnapshot();
    napi_create_uint32(env, progress.lastDecoderSubmittedFrameId, &value);
    napi_set_named_property(env, object, "lastSubmittedFrameId", value);
    napi_create_uint32(env, progress.lastDecoderOutputFrameId, &value);
    napi_set_named_property(env, object, "lastOutputFrameId", value);
    napi_create_uint32(env, progress.lastRenderCalledFrameId, &value);
    napi_set_named_property(env, object, "lastRenderCalledFrameId", value);
    napi_create_double(env, static_cast<double>(progress.decoderSubmitted), &value);
    napi_set_named_property(env, object, "decoderSubmitted", value);
    napi_create_double(env, static_cast<double>(progress.decoderOutput), &value);
    napi_set_named_property(env, object, "decoderOutput", value);
    napi_create_double(env, static_cast<double>(progress.renderCalled), &value);
    napi_set_named_property(env, object, "renderCalled", value);
    napi_create_double(env, static_cast<double>(progress.generation), &value);
    napi_set_named_property(env, object, "decoderGeneration", value);
    napi_get_boolean(env, g_decoder->isAwaitingKeyframe(), &value);
    napi_set_named_property(env, object, "awaitingKeyframe", value);
    return object;
}

}  // namespace

void RegisterDecoderEventNapi(
    napi_env env,
    napi_value exports,
    superconnect::VideoDecoder& decoder
) {
    g_decoder = &decoder;
    napi_property_descriptor descriptors[] = {
        {"setDecoderEventCallback", nullptr, SetDecoderEventCallback,
         nullptr, nullptr, nullptr, napi_default, nullptr},
        {"decoderStats", nullptr, DecoderStats, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(
        env,
        exports,
        sizeof(descriptors) / sizeof(descriptors[0]),
        descriptors
    );
}
