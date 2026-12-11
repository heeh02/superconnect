#pragma once

#include "superconnect_media_ledger.h"

#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_ANDROID_STANDARD_MEDIA_EXPORT __attribute__((visibility("default")))
#else
#define SC_ANDROID_STANDARD_MEDIA_EXPORT
#endif

extern "C" SC_ANDROID_STANDARD_MEDIA_EXPORT std::uint32_t
sc_android_standard_source_media_ledger_active_marker_v1(void);

namespace superconnect::android_standard_media {

struct Handle { ScMediaLedgerV1* ledger = nullptr; };

ScStatus New(std::uint32_t max_pending, std::uint64_t stream_generation,
             std::uint64_t first_token, Handle** output);
ScStatus Apply(Handle* handle, const ScMediaLedgerEventV1& event,
               ScMediaLedgerOutcomeV1* output);
ScStatus Snapshot(Handle* handle, ScMediaLedgerSnapshotV1* output);
ScStatus Free(Handle* handle);

}  // namespace superconnect::android_standard_media

#undef SC_ANDROID_STANDARD_MEDIA_EXPORT
