#pragma once

#include <napi/native_api.h>

namespace superconnect {

// Registers the experimental capture-only boundary. It emits copied encoded samples to ArkTS,
// but deliberately knows nothing about SC-RECORD, Session, or transport.
void RegisterSourceCaptureNapi(napi_env env, napi_value exports);
/** Registers the source-only keyframe request effect used by media recovery. */
void RegisterSourceKeyframeNapi(napi_env env, napi_value exports);

} // namespace superconnect
