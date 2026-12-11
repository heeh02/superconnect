#pragma once

#include <stdint.h>
#include <napi/native_api.h>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_RECORD_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_RECORD_EXPORT
#endif

#ifdef __cplusplus
extern "C" {
#endif

SC_HARMONY_RECORD_EXPORT uint32_t sc_harmony_authenticated_records_active_marker_v1(void);

#ifdef __cplusplus
}
#endif

void RegisterCoreRecordNapi(napi_env env, napi_value exports);
