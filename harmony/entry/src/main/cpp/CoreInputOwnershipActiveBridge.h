#pragma once

#include "superconnect_input_ownership.h"

#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_INPUT_OWNERSHIP_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_INPUT_OWNERSHIP_EXPORT
#endif

extern "C" SC_HARMONY_INPUT_OWNERSHIP_EXPORT uint32_t
sc_harmony_input_ownership_active_marker_v1(void);

namespace superconnect::input_ownership {

/** One serial owner of the platform-neutral Rust input-control reducer. */
class InputOwnershipOwner final {
public:
    explicit InputOwnershipOwner(const ScInputOwnershipConfigV1& config);
    InputOwnershipOwner(const InputOwnershipOwner&) = delete;
    InputOwnershipOwner& operator=(const InputOwnershipOwner&) = delete;
    ~InputOwnershipOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScInputOwnershipEventV1& event,
                   ScInputOwnershipEffectV1* effects,
                   std::size_t capacity,
                   uint32_t* count);
    ScInputOwnershipSnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScInputOwnershipV1* handle_ = nullptr;
};

} // namespace superconnect::input_ownership

#undef SC_HARMONY_INPUT_OWNERSHIP_EXPORT
