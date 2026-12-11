#pragma once

#include "superconnect_admission.h"

#include <array>
#include <cstddef>
#include <cstdint>

#if defined(_WIN32)
#define SC_HARMONY_ADMISSION_EXPORT __declspec(dllexport)
#else
#define SC_HARMONY_ADMISSION_EXPORT __attribute__((visibility("default")))
#endif

extern "C" SC_HARMONY_ADMISSION_EXPORT uint32_t
sc_harmony_admission_active_marker_v1(void);

namespace superconnect::admission {

constexpr std::size_t kMaxEffects = 4;

struct EffectBatch {
    std::array<ScAdmissionEffectV1, kMaxEffects> values{};
    std::size_t count = 0;
};

/** Single-owner, serial adapter over the portable Rust admission ABI. */
class AdmissionOwner final {
  public:
    explicit AdmissionOwner(uint32_t maxPending);
    ~AdmissionOwner();

    AdmissionOwner(const AdmissionOwner&) = delete;
    AdmissionOwner& operator=(const AdmissionOwner&) = delete;

    bool IsOpen() const;
    ScStatus Apply(uint32_t kind, uint64_t owner, uint64_t token,
                   EffectBatch* output);
    ScStatus Snapshot(ScAdmissionSnapshotV1* output) const;
    void Close();

  private:
    ScAdmissionV1* handle_ = nullptr;
};

} // namespace superconnect::admission

#undef SC_HARMONY_ADMISSION_EXPORT
