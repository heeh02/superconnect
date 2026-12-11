#pragma once
#include <cstddef>
#include <cstdint>

#include "superconnect_media_recovery.h"

#if defined(_WIN32)
#define SC_HARMONY_MEDIA_RECOVERY_EXPORT __declspec(dllexport)
#else
#define SC_HARMONY_MEDIA_RECOVERY_EXPORT __attribute__((visibility("default")))
#endif

extern "C" SC_HARMONY_MEDIA_RECOVERY_EXPORT std::uint32_t
sc_harmony_media_recovery_active_marker_v1(void);

namespace superconnect::source_recovery {

class MediaOwner final {
public:
    explicit MediaOwner(const ScMediaRecoveryConfigV1& config);
    MediaOwner(const MediaOwner&) = delete;
    MediaOwner& operator=(const MediaOwner&) = delete;
    ~MediaOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScMediaRecoveryEventV1& event,
                   ScMediaRecoveryEffectV1* effects,
                   std::size_t capacity, std::uint32_t* count);
    ScMediaRecoverySnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScMediaRecoveryV1* handle_ = nullptr;
};

} // namespace superconnect::source_recovery
