// Superconnect native entry — registers the napi module "superconnect",
// binds the ArkUI XComponent surface to the decoder, and exposes pushVideo()/
// setVideoSize() to ArkTS.
// ArkTS side:  import sc from 'libsuperconnect.so'
//              XComponent({ type: XComponentType.SURFACE, libraryname: 'superconnect' })
//
// Build & verify in DevEco Studio (HarmonyOS NEXT, compatible API 23+).
#include <cstdint>
#include <cmath>
#include <cstring>
#include <string>

#include <napi/native_api.h>
#include <ace/xcomponent/native_interface_xcomponent.h>

#include "video_decoder.h"
#include "CoreAdmissionNapi.h"
#include "CoreAuthNapi.h"
#include "CoreCapabilityNapi.h"
#include "CoreCapabilityIntentV2ActiveNapi.h"
#include "CoreConnectionRecoveryNapi.h"
#include "CoreListenerNapi.h"
#include "CoreInputOwnershipNapi.h"
#include "CoreMediaRecoveryNapi.h"
#include "CoreReceiverPresentationActiveBridge.h"
#include "CoreReceiverPresentationNapi.h"
#include "CoreReceiverProgressActiveBridge.h"
#include "CoreReceiverProgressNapi.h"
#include "CoreSecureConnectionNapi.h"
#include "CoreSessionNapi.h"
#include "CoreUdpVideoNapi.h"
#include "CoreWireNapi.h"
#include "DecoderEventNapi.h"
#include "CommercialGrantNapi.h"
#include "SourceCaptureNapi.h"
#include "SourceVideoSealNapi.h"

namespace {
struct AppContext {
    superconnect::VideoDecoder decoder;
    OHNativeWindow* window = nullptr;
    int32_t width = 2560;   // overridden by setVideoSize()
    int32_t height = 1600;
    int32_t frameRate = 0;  // optional setVideoSize() 3rd arg; 0 = no frame-rate hint
    bool sizeKnown = false;

    // Pending decoder config, mirrored from setCodec()/setHdr()/setLowLatency() — the decoder object
    // itself is a black box (it doesn't expose these back), so the tuple compare below needs our own
    // copies. codecMime default must match VideoDecoder::codecMime_'s default.
    std::string codecMime = OH_AVCODEC_MIMETYPE_VIDEO_AVC;
    bool hdr = false;
    bool lowLatency = false;

    // Static config tuple the RUNNING decoder was actually started with. A repeated identical config
    // must NOT restart the codec: the anchor gate would re-arm, and on the reliable TCP path (no
    // request_keyframe) with an idle Mac desktop the picture would freeze until content changes.
    // frameRate is intentionally NOT part of this tuple: it is only a scheduling hint. A refresh-rate
    // update must not tear down the hardware decoder or re-arm the keyframe gate.
    bool started = false;
    int32_t startedWidth = 0;
    int32_t startedHeight = 0;
    int32_t startedFrameRate = 0;
    std::string startedCodecMime;
    bool startedHdr = false;
    bool startedLowLatency = false;

    // End one authenticated media generation without discarding the negotiated tuple. The next
    // video_config (even if byte-identical) rebuilds a fresh codec because started=false, preventing
    // old pending/in-flight access units and reference state from crossing a client boundary.
    void resetVideoSession() {
        decoder.stop();
        started = false;
    }

    bool resetFatalVideoSession(std::uint64_t expectedGeneration) {
        if (!decoder.stopFatalGeneration(expectedGeneration)) return false;
        started = false;
        return true;
    }

    std::uint64_t tryStart() {
        if (window == nullptr || !sizeKnown) return 0;
        // Restart only when the config actually changed (or the decoder isn't running); a byte-identical
        // repeat (e.g. fast back-and-forth rotation re-sends the same video_config) is a no-op.
        if (started && startedWidth == width && startedHeight == height
            && startedCodecMime == codecMime
            && startedHdr == hdr && startedLowLatency == lowLatency) {
            return decoder.currentGeneration();
        }
        decoder.stop();
        if (decoder.start(window, width, height, frameRate)) {
            started = true;
            startedWidth = width;
            startedHeight = height;
            startedFrameRate = frameRate;
            startedCodecMime = codecMime;
            startedHdr = hdr;
            startedLowLatency = lowLatency;
            return decoder.currentGeneration();
        } else {
            started = false;   // let the next tryStart (surface recreate / video_config) retry
            return 0;
        }
    }
};

AppContext g_ctx;

// ── XComponent surface lifecycle ─────────────────────────────────────────────
void OnSurfaceCreated(OH_NativeXComponent* component, void* window) {
    g_ctx.window = static_cast<OHNativeWindow*>(window);
    uint64_t w = 0, h = 0;
    OH_NativeXComponent_GetXComponentSize(component, window, &w, &h);
    static_cast<void>(g_ctx.tryStart());
}

void OnSurfaceChanged(OH_NativeXComponent* /*component*/, void* /*window*/) {}

void OnSurfaceDestroyed(OH_NativeXComponent* /*component*/, void* /*window*/) {
    g_ctx.resetVideoSession();   // next tryStart must rebuild even for an unchanged config tuple
    g_ctx.window = nullptr;
    // Surface loss is a real recovery boundary, but not a new authenticated media lineage. Keep the
    // current receiver-progress generation and require a fresh anchor DecoderOutput before Active.
    static_cast<void>(superconnect::receiver_progress::SharedReceiverProgressOwner().RecordLifecycle(
        SC_RECEIVER_PROGRESS_EVENT_RECOVERY_STARTED));
}

void DispatchTouchEvent(OH_NativeXComponent* /*component*/, void* /*window*/) {
    // Phase 2: capture pen/touch here (OH_NativeXComponent_GetTouchEvent /
    // ui_input_event.h GetToolType/Pressure/Tilt/GetHistory*) → INPUT channel.
}

OH_NativeXComponent_Callback g_xcomponentCallback = {
    .OnSurfaceCreated = OnSurfaceCreated,
    .OnSurfaceChanged = OnSurfaceChanged,
    .OnSurfaceDestroyed = OnSurfaceDestroyed,
    .DispatchTouchEvent = DispatchTouchEvent,
};

// ── napi functions callable from ArkTS ───────────────────────────────────────
napi_value SetVideoSize(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    int32_t w = 0, h = 0;
    napi_get_value_int32(env, args[0], &w);
    napi_get_value_int32(env, args[1], &h);
    // Optional 3rd arg: negotiated frame rate (0/absent = no OH_MD_KEY_FRAME_RATE hint). Older JS
    // callers pass only width/height — argc reflects what was actually supplied.
    int32_t frameRate = 0;
    if (argc >= 3 && args[2] != nullptr) {
        napi_get_value_int32(env, args[2], &frameRate);
    }
    // Always assign — 0 CLEARS the hint. (Only updating when >0 let a hint negotiated by a previous
    // session stick across sessions.)
    g_ctx.frameRate = frameRate;
    std::uint64_t generation = 0;
    if (w > 0 && h > 0) {
        // A video_config always means a NEW stream (connect / rotation re-negotiation), so the decoder
        // must be rebuilt whenever the config actually changed: start() early-returns when started, and
        // the pre-fix code stopped only on a SIZE change — so a second session in the same app lifetime
        // kept the PREVIOUS codec instance: after a codec switch (HEVC↔H.264) the new stream was fed to
        // a decoder still configured for the old codec → undecodable → the surface kept presenting the
        // LAST frame of the old session ("断开重连后画面卡死，必须重启平板 App"). A codec switch always
        // changes the config tuple, so tryStart()'s tuple compare preserves that fix — while making a
        // byte-identical repeat video_config (fast back-and-forth rotation) a no-op instead of a full
        // codec restart that re-arms the keyframe gate and, on the reliable TCP path (no request_keyframe)
        // with an idle desktop, freezes the picture until the content next changes.
        // Sole caller: ReceiverConnection's video_config handler.
        g_ctx.width = w;
        g_ctx.height = h;
        g_ctx.sizeKnown = true;
        generation = g_ctx.tryStart();
    }
    napi_value result = nullptr;
    napi_create_double(env, static_cast<double>(generation), &result);
    return result;
}

napi_value PushVideo(napi_env env, napi_callback_info info) {
    size_t argc = 3;
    napi_value args[3] = {nullptr, nullptr, nullptr};
    auto resultValue = [env](superconnect::PushAccessUnitResult result) -> napi_value {
        napi_value value = nullptr;
        if (napi_create_int32(env, static_cast<int32_t>(result), &value) != napi_ok) {
            return nullptr;
        }
        return value;
    };
    if (napi_get_cb_info(env, info, &argc, args, nullptr, nullptr) != napi_ok || argc < 2
        || args[0] == nullptr || args[1] == nullptr) {
        return resultValue(superconnect::PushAccessUnitResult::InputFailure);
    }

    // Honor the typed-array view's byteOffset/byteLength (data already points at
    // byteOffset; length is the element/byte count for a Uint8Array).
    napi_typedarray_type type;
    size_t length = 0;
    void* data = nullptr;
    napi_value arraybuffer = nullptr;
    size_t byteOffset = 0;
    if (napi_get_typedarray_info(env, args[0], &type, &length, &data, &arraybuffer, &byteOffset) != napi_ok
        || type != napi_uint8_array || data == nullptr || length == 0) {
        return resultValue(superconnect::PushAccessUnitResult::InputFailure);
    }
    bool isKeyframe = false;
    if (napi_get_value_bool(env, args[1], &isKeyframe) != napi_ok) {
        return resultValue(superconnect::PushAccessUnitResult::InputFailure);
    }
    // Optional 3rd arg (FrameIdentityV1): the Mac's sourceFrameID from the VideoFrameMeta header
    // (0 = legacy/unknown). Older JS callers pass only (payload, isKeyframe) — argc reflects that.
    uint32_t sourceFrameId = 0;
    if (argc >= 3 && args[2] != nullptr) {
        if (napi_get_value_uint32(env, args[2], &sourceFrameId) != napi_ok) {
            return resultValue(superconnect::PushAccessUnitResult::InputFailure);
        }
    }

    return resultValue(g_ctx.decoder.pushAccessUnit(
        static_cast<const uint8_t*>(data),
        length,
        isKeyframe,
        sourceFrameId
    ));
}

// supportsHevc(): true if the device has a HARDWARE HEVC decoder.
napi_value SupportsHevc(napi_env env, napi_callback_info /*info*/) {
    OH_AVCapability* cap = OH_AVCodec_GetCapabilityByCategory(OH_AVCODEC_MIMETYPE_VIDEO_HEVC, false, HARDWARE);
    napi_value result;
    napi_get_boolean(env, cap != nullptr, &result);
    return result;
}

// hdrDecodeCaps(): does the HARDWARE HEVC decoder do 10-bit / HDR? Bitmask:
//   bit0 (1) = HEVC Main10 (10-bit)      bit1 (2) = Main10 HDR10 (PQ)
// There is no shell oracle for this on HarmonyOS, so the app must probe the
// decoder's supported profiles at runtime. This is the decisive HDR gate.
napi_value HdrDecodeCaps(napi_env env, napi_callback_info /*info*/) {
    int32_t mask = 0;
    OH_AVCapability* cap = OH_AVCodec_GetCapabilityByCategory(OH_AVCODEC_MIMETYPE_VIDEO_HEVC, false, HARDWARE);
    if (cap != nullptr) {
        const int32_t* profiles = nullptr;
        uint32_t num = 0;
        if (OH_AVCapability_GetSupportedProfiles(cap, &profiles, &num) == AV_ERR_OK && profiles != nullptr) {
            for (uint32_t i = 0; i < num; ++i) {
                if (profiles[i] == HEVC_PROFILE_MAIN_10) { mask |= 1; }
                if (profiles[i] == HEVC_PROFILE_MAIN_10_HDR10) { mask |= 2; }
            }
        }
    }
    napi_value result;
    napi_create_int32(env, mask, &result);
    return result;
}

// setCodec("h264"|"hevc"): choose the decoder MIME (call before frames arrive).
napi_value SetCodec(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    char buf[32] = {0};
    size_t len = 0;
    if (napi_get_value_string_utf8(env, args[0], buf, sizeof(buf), &len) == napi_ok) {
        const char* mime = (std::strcmp(buf, "hevc") == 0)
            ? OH_AVCODEC_MIMETYPE_VIDEO_HEVC : OH_AVCODEC_MIMETYPE_VIDEO_AVC;
        g_ctx.decoder.setCodec(mime);
        g_ctx.codecMime = mime;   // mirror for tryStart()'s config-tuple compare (decoder is a black box)
    }
    return nullptr;
}

// setHdr("off"|"hlg"|"pq"): enable 10-bit HDR decode + BT.2020 presentation (call before frames).
napi_value SetHdr(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    char buf[16] = {0};
    size_t len = 0;
    if (napi_get_value_string_utf8(env, args[0], buf, sizeof(buf), &len) == napi_ok) {
        const bool on = std::strcmp(buf, "off") != 0;
        g_ctx.decoder.setHdr(on);
        g_ctx.hdr = on;   // mirror for tryStart()'s config-tuple compare
    }
    return nullptr;
}

// setLowLatency(bool): paid pro-mode → shallower decode queue (call before/with video_config).
napi_value SetLowLatency(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool on = false;
    if (napi_get_value_bool(env, args[0], &on) == napi_ok) {
        g_ctx.decoder.setLowLatency(on);
        g_ctx.lowLatency = on;   // mirror for tryStart()'s config-tuple compare
    }
    return nullptr;
}

// resetVideoSession([expectedFatalGeneration]): without an argument, active-peer disposal unconditionally
// tears down the decoder. With a generation, only that currently-fatal codec may be detached; stale or
// duplicate JS work returns false and cannot destroy the replacement generation.
napi_value ResetVideoSession(napi_env env, napi_callback_info info) {
    size_t argc = 1;
    napi_value args[1] = {nullptr};
    napi_get_cb_info(env, info, &argc, args, nullptr, nullptr);
    bool reset = true;
    if (argc >= 1 && args[0] != nullptr) {
        double raw = 0;
        if (napi_get_value_double(env, args[0], &raw) != napi_ok
            || !std::isfinite(raw) || std::floor(raw) != raw
            || raw < 1.0 || raw > 9007199254740991.0
        ) {
            reset = false;
        } else {
            reset = g_ctx.resetFatalVideoSession(static_cast<std::uint64_t>(raw));
        }
    } else {
        g_ctx.resetVideoSession();
    }
    napi_value out = nullptr;
    napi_get_boolean(env, reset, &out);
    return out;
}

// isAwaitingKeyframe(): true while the picture is frozen waiting for a keyframe (the ink overlay
// reads it to pause its fade so local ink survives a resync freeze).
napi_value IsAwaitingKeyframe(napi_env env, napi_callback_info info) {
    napi_value out;
    napi_get_boolean(env, g_ctx.decoder.isAwaitingKeyframe(), &out);
    return out;
}

napi_value Init(napi_env env, napi_value exports) {
    RegisterCoreAdmissionNapi(env, exports);
    RegisterCoreAuthNapi(env, exports);
    RegisterCoreCapabilityNapi(env, exports);
    RegisterCoreCapabilityIntentV2ActiveNapi(env, exports);
    RegisterCoreConnectionRecoveryNapi(env, exports);
    RegisterCoreListenerNapi(env, exports);
    RegisterCoreInputOwnershipNapi(env, exports);
    RegisterCoreMediaRecoveryNapi(env, exports);
    RegisterCoreReceiverPresentationNapi(env, exports);
    RegisterCoreReceiverProgressNapi(env, exports);
    RegisterCoreSecureConnectionNapi(env, exports);
    superconnect::RegisterSourceVideoSealNapi(env, exports);
    RegisterCoreSessionNapi(env, exports);
    RegisterCoreUdpVideoNapi(env, exports);
    RegisterCoreWireNapi(env, exports);
    RegisterDecoderEventNapi(env, exports, g_ctx.decoder);
    RegisterCommercialGrantNapi(env, exports);
    superconnect::RegisterSourceCaptureNapi(env, exports);
    napi_property_descriptor desc[] = {
        {"setVideoSize", nullptr, SetVideoSize, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"pushVideo", nullptr, PushVideo, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"supportsHevc", nullptr, SupportsHevc, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"hdrDecodeCaps", nullptr, HdrDecodeCaps, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setCodec", nullptr, SetCodec, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setHdr", nullptr, SetHdr, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"setLowLatency", nullptr, SetLowLatency, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"resetVideoSession", nullptr, ResetVideoSession, nullptr, nullptr, nullptr, napi_default, nullptr},
        {"isAwaitingKeyframe", nullptr, IsAwaitingKeyframe, nullptr, nullptr, nullptr, napi_default, nullptr},
    };
    napi_define_properties(env, exports, sizeof(desc) / sizeof(desc[0]), desc);

    // Grab the XComponent instance the ArkUI XComponent (libraryname:'superconnect')
    // injected into our module exports, and register surface callbacks.
    napi_value exportInstance = nullptr;
    if (napi_get_named_property(env, exports, OH_NATIVE_XCOMPONENT_OBJ, &exportInstance) == napi_ok) {
        OH_NativeXComponent* nativeXComponent = nullptr;
        if (napi_unwrap(env, exportInstance, reinterpret_cast<void**>(&nativeXComponent)) == napi_ok &&
            nativeXComponent != nullptr) {
            OH_NativeXComponent_RegisterCallback(nativeXComponent, &g_xcomponentCallback);
        }
    }
    return exports;
}

}  // namespace

static napi_module g_module = {
    .nm_version = 1,
    .nm_flags = 0,
    .nm_filename = nullptr,
    .nm_register_func = Init,
    .nm_modname = "superconnect",
    .nm_priv = nullptr,
    .reserved = {0},
};

extern "C" __attribute__((constructor)) void RegisterSuperconnectModule(void) {
    napi_module_register(&g_module);
}
