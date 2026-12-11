#pragma once

#include "superconnect_session.h"

#include <cstddef>
#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_SESSION_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_SESSION_EXPORT
#endif

extern "C" SC_HARMONY_SESSION_EXPORT uint32_t sc_harmony_session_active_marker_v1(void);

namespace superconnect::session {

class SessionOwner final {
public:
    explicit SessionOwner(const ScSessionConfigV1& config);
    SessionOwner(const SessionOwner&) = delete;
    SessionOwner& operator=(const SessionOwner&) = delete;
    ~SessionOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScSessionEventV1& event, ScSessionEffectV1* effects,
                   std::size_t capacity, uint32_t* count);
    ScSessionSnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScSessionV1* handle_ = nullptr;
};

} // namespace superconnect::session

#undef SC_HARMONY_SESSION_EXPORT
