#pragma once

#include <cstdint>
#include <string>
#include <vector>

#include <napi/native_api.h>

namespace superconnect {

enum class SourceCaptureEventKind : uint8_t { Video, State };

struct SourceCaptureEventData {
    SourceCaptureEventKind kind = SourceCaptureEventKind::State;
    uint64_t generation = 0;
    bool terminal = false;
    std::string state;
    std::vector<uint8_t> bytes;
    int64_t ptsUs = 0;
    bool keyframe = false;
    int32_t stateCode = 0;
    int32_t errorCode = 0;
    int32_t width = 0;
    int32_t height = 0;
};

bool EmitSourceCaptureEvent(napi_env env, napi_value object,
                            const SourceCaptureEventData& event);

} // namespace superconnect
