#pragma once

#include "superconnect_listener_lifecycle.h"

#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_LISTENER_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_LISTENER_EXPORT
#endif

extern "C" SC_HARMONY_LISTENER_EXPORT std::uint32_t
sc_harmony_listener_active_marker_v1(void);

namespace superconnect::listener {

class ListenerOwner final {
public:
    explicit ListenerOwner(const ScListenerLifecycleConfigV1& config);
    ListenerOwner(const ListenerOwner&) = delete;
    ListenerOwner& operator=(const ListenerOwner&) = delete;
    ~ListenerOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScListenerLifecycleEventV1& event,
                   ScListenerLifecycleEffectV1* effects,
                   std::size_t capacity, std::uint32_t* count);
    ScListenerLifecycleSnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScListenerLifecycleV1* handle_ = nullptr;
};

} // namespace superconnect::listener

#undef SC_HARMONY_LISTENER_EXPORT
