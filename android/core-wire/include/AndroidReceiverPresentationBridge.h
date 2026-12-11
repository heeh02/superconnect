#pragma once

#include "superconnect_receiver_presentation.h"

#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_PRESENTATION_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_PRESENTATION_EXPORT
#endif

extern "C" SC_ANDROID_PRESENTATION_EXPORT std::uint32_t
sc_android_receiver_presentation_active_marker_v1(void);

namespace superconnect::android_receiver_presentation {

struct Handle {
    ScReceiverPresentationV1* presentation = nullptr;
};

struct Event {
    std::uint32_t type = 0;
    std::uint32_t reason = 0;
    std::uint32_t first = 0;
    std::uint32_t second = 0;
    std::uint32_t third = 0;
    std::uint32_t flags = 0;
    std::uint64_t generation = 0;
    std::uint64_t revision = 0;
};

ScStatus New(bool input_return_supported, Handle** output);
ScStatus Apply(Handle* handle, const Event& event, ScReceiverPresentationUpdateV1* output);
ScStatus Snapshot(const Handle* handle, ScReceiverPresentationSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_receiver_presentation

#undef SC_ANDROID_PRESENTATION_EXPORT
