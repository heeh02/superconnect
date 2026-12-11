#include "SourceCaptureNapiEvents.h"

#include <cstring>

namespace superconnect {
namespace {

bool SetString(napi_env env, napi_value object, const char* name, const char* value) {
    napi_value property = nullptr;
    return napi_create_string_utf8(env, value, NAPI_AUTO_LENGTH, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}
bool SetInt32(napi_env env, napi_value object, const char* name, int32_t value) {
    napi_value property = nullptr;
    return napi_create_int32(env, value, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}
bool SetDouble(napi_env env, napi_value object, const char* name, double value) {
    napi_value property = nullptr;
    return napi_create_double(env, value, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}
bool SetBool(napi_env env, napi_value object, const char* name, bool value) {
    napi_value property = nullptr;
    return napi_get_boolean(env, value, &property) == napi_ok &&
        napi_set_named_property(env, object, name, property) == napi_ok;
}

} // namespace

bool EmitSourceCaptureEvent(napi_env env, napi_value object,
                            const SourceCaptureEventData& event) {
    if (event.kind == SourceCaptureEventKind::Video) {
        napi_value data = nullptr;
        void* destination = nullptr;
        bool valid = napi_create_arraybuffer(env, event.bytes.size(), &destination, &data) == napi_ok &&
            (event.bytes.empty() || destination != nullptr);
        if (valid && !event.bytes.empty()) std::memcpy(destination, event.bytes.data(), event.bytes.size());
        return valid && napi_set_named_property(env, object, "data", data) == napi_ok &&
            SetString(env, object, "type", "video") &&
            SetDouble(env, object, "generation", static_cast<double>(event.generation)) &&
            SetDouble(env, object, "ptsUs", static_cast<double>(event.ptsUs)) &&
            SetBool(env, object, "keyframe", event.keyframe) &&
            SetInt32(env, object, "width", event.width) && SetInt32(env, object, "height", event.height);
    }
    return SetString(env, object, "type", "state") &&
        SetDouble(env, object, "generation", static_cast<double>(event.generation)) &&
        SetString(env, object, "state", event.state.c_str()) &&
        SetInt32(env, object, "code", event.stateCode) &&
        SetInt32(env, object, "errorCode", event.errorCode);
}

} // namespace superconnect
