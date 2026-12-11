#pragma once

#include "superconnect_capability_intent_v2.h"

#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_INTENT_V2_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_INTENT_V2_EXPORT
#endif

extern "C" SC_HARMONY_INTENT_V2_EXPORT std::uint32_t
sc_harmony_capability_intent_v2_active_marker_v2(void);

namespace superconnect::capability_intent_v2 {

/** Single-owner active seam. Rust owns every negotiation transition and decision. */
class ActiveOwner final {
public:
    explicit ActiveOwner(const ScCapabilityIntentConfigV2& config);
    ActiveOwner(const ActiveOwner&) = delete;
    ActiveOwner& operator=(const ActiveOwner&) = delete;
    ~ActiveOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScCapabilityIntentEventV2& event,
                   ScCapabilityIntentEffectV2* effects,
                   std::size_t capacity, std::size_t* count);
    ScCapabilityIntentSnapshotV2 Snapshot() const;
    ScStatus Close();

private:
    ScCapabilityIntentNegotiationV2* handle_ = nullptr;
};

} // namespace superconnect::capability_intent_v2

#undef SC_HARMONY_INTENT_V2_EXPORT
