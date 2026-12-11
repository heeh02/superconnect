#pragma once

#include "superconnect_capability.h"

#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_CAPABILITY_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_CAPABILITY_EXPORT
#endif

extern "C" SC_HARMONY_CAPABILITY_EXPORT std::uint32_t
sc_harmony_capability_active_marker_v1(void);

namespace superconnect::capability {

class CapabilityOwner final {
public:
    explicit CapabilityOwner(const ScCapabilityConfigV1& config);
    CapabilityOwner(const CapabilityOwner&) = delete;
    CapabilityOwner& operator=(const CapabilityOwner&) = delete;
    ~CapabilityOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScCapabilityEventV1& event, ScCapabilityEffectV1* effects,
                   std::size_t capacity, std::size_t* count);
    ScCapabilitySnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScCapabilityNegotiationV1* handle_ = nullptr;
};

} // namespace superconnect::capability

#undef SC_HARMONY_CAPABILITY_EXPORT
