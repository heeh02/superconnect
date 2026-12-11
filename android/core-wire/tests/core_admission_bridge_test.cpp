#include "AndroidAdmissionBridge.h"

#include <cstdint>

namespace admission = superconnect::android_admission;

int main() {
    admission::Handle* handle = nullptr;
    if (admission::New(2, &handle) != SC_OK || handle == nullptr) return 1;

    admission::Effects effects{};
    if (admission::Apply(handle, SC_ADMISSION_EVENT_ACCEPTED, 11, 0, &effects) != SC_OK ||
        effects.written != 1 || effects.values[0].kind != SC_ADMISSION_EFFECT_ARM_TIMER ||
        effects.values[0].token == 0) {
        return 2;
    }
    const std::uint64_t token = effects.values[0].token;
    if (admission::Apply(handle, SC_ADMISSION_EVENT_AUTHENTICATED, 11, 0, &effects) != SC_OK ||
        effects.written != 2 || effects.values[0].kind != SC_ADMISSION_EFFECT_CANCEL_TIMER ||
        effects.values[1].kind != SC_ADMISSION_EFFECT_CLAIM) {
        return 3;
    }
    if (admission::Apply(handle, SC_ADMISSION_EVENT_TIMED_OUT, 11, token, &effects) != SC_OK ||
        effects.written != 0) {
        return 4;
    }

    ScAdmissionSnapshotV1 snapshot{};
    if (admission::Snapshot(handle, &snapshot) != SC_OK || snapshot.active_owner != 11 ||
        snapshot.pending_count != 0) {
        return 5;
    }
    return admission::Free(handle) == SC_OK ? 0 : 6;
}
