#include "SourceCaptureNapi.h"

#include <napi/native_api.h>
#include <cstddef>

extern "C" bool sc_harmony_source_capture_request_keyframe_v1(void);

namespace {

napi_value RequestSourceKeyframe(napi_env env, napi_callback_info info) {
    std::size_t argc = 0;
    if (napi_get_cb_info(env, info, &argc, nullptr, nullptr, nullptr) != napi_ok || argc != 0) {
        napi_throw_error(env, nullptr, "requestSourceKeyframe takes no arguments");
        return nullptr;
    }
    napi_value output = nullptr;
    napi_get_boolean(env, sc_harmony_source_capture_request_keyframe_v1(), &output);
    return output;
}

} // namespace

namespace superconnect {

void RegisterSourceKeyframeNapi(napi_env env, napi_value exports) {
    napi_property_descriptor descriptor = {
        "requestSourceKeyframe", nullptr, RequestSourceKeyframe, nullptr, nullptr, nullptr,
        napi_default, nullptr,
    };
    napi_define_properties(env, exports, 1, &descriptor);
}

} // namespace superconnect
