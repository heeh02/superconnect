#include <napi/native_api.h>

#include "CoreUdpVideoNapi.h"
#include "CoreWireNapi.h"

extern "C" __attribute__((visibility("default")))
napi_value napi_register_module_v1(napi_env env, napi_value exports) {
    RegisterCoreUdpVideoNapi(env, exports);
    RegisterCoreWireNapi(env, exports);
    return exports;
}
