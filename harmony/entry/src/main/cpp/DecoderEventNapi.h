#pragma once

#include <napi/native_api.h>

namespace superconnect {
class VideoDecoder;
}

/// Registers the decoder progress/event binding family against one process-lifetime decoder owner.
/// The bridge never owns the decoder and invokes no ArkTS callback from a codec thread.
void RegisterDecoderEventNapi(
    napi_env env,
    napi_value exports,
    superconnect::VideoDecoder& decoder
);
