#pragma once

#include <cstddef>
#include <cstdint>

#include "superconnect_connection_recovery.h"

#if defined(_WIN32)
#define SC_HARMONY_CONNECTION_RECOVERY_EXPORT __declspec(dllexport)
#else
#define SC_HARMONY_CONNECTION_RECOVERY_EXPORT __attribute__((visibility("default")))
#endif

extern "C" SC_HARMONY_CONNECTION_RECOVERY_EXPORT std::uint32_t
sc_harmony_connection_recovery_active_marker_v1(void);

namespace superconnect::source_recovery {

class ConnectionOwner final {
public:
    explicit ConnectionOwner(const ScConnectionRecoveryConfigV1& config);
    ConnectionOwner(const ConnectionOwner&) = delete;
    ConnectionOwner& operator=(const ConnectionOwner&) = delete;
    ~ConnectionOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScConnectionRecoveryEventV1& event,
                   ScConnectionRecoveryEffectV1* effects,
                   std::size_t capacity, std::uint32_t* count);
    ScConnectionRecoverySnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScConnectionRecoveryV1* handle_ = nullptr;
};

} // namespace superconnect::source_recovery

#undef SC_HARMONY_CONNECTION_RECOVERY_EXPORT
