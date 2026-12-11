#include "AndroidStandardSourceMediaRecoveryBridge.h"

#include <array>
#include <cstdint>
#include <string>
#include <vector>

namespace recovery = superconnect::android_standard_media_recovery;

namespace {

bool Apply(recovery::Handle* handle, std::uint32_t type, std::uint64_t generation,
           std::uint64_t recovery_id, std::uint64_t timer_id, std::uint64_t source_frame_id,
           recovery::Effects* effects) {
    return recovery::Apply(handle,
                           {type, generation, recovery_id, timer_id, source_frame_id}, effects) ==
        SC_OK;
}

bool Has(const recovery::Effects& effects, std::uint32_t type, std::uint64_t recovery_id,
         std::uint64_t source_frame_id) {
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        if (effect.type == type && effect.recovery_id == recovery_id &&
            effect.source_frame_id == source_frame_id) return true;
    }
    return false;
}

}  // namespace

int main() {
    if (recovery::Marker() != SC_API_VERSION_V1) return 1;
    recovery::Handle* handle = nullptr;
    if (recovery::New(9, 3, 41, 71, &handle) != SC_OK || handle == nullptr) return 2;

    recovery::Effects effects{};
    if (!Apply(handle, SC_MEDIA_RECOVERY_EVENT_LOSS_DETECTED, 9, 0, 0, 0, &effects) ||
        effects.written != 3 ||
        effects.values[0].type != SC_MEDIA_RECOVERY_EFFECT_PAUSE_AUXILIARY ||
        effects.values[1].type != SC_MEDIA_RECOVERY_EFFECT_REQUEST_RELIABLE_ANCHOR ||
        effects.values[2].type != SC_MEDIA_RECOVERY_EFFECT_ARM_TIMEOUT) return 3;

    if (!Apply(handle, SC_MEDIA_RECOVERY_EVENT_ANCHOR_PREPARED, 9, 41, 0, 301, &effects) ||
        effects.written != 1 ||
        !Has(effects, SC_MEDIA_RECOVERY_EFFECT_SUBMIT_RELIABLE_ANCHOR, 41, 301)) return 4;
    if (!Apply(handle, SC_MEDIA_RECOVERY_EVENT_LOCAL_SUBMITTED, 9, 41, 0, 301, &effects) ||
        effects.written != 0) return 5;

    ScMediaRecoverySnapshotV1 snapshot{};
    if (recovery::Snapshot(handle, &snapshot) != SC_OK ||
        snapshot.state != SC_MEDIA_RECOVERY_STATE_AWAITING_RECEIVER_ACCEPTANCE) return 6;
    if (!Apply(handle, SC_MEDIA_RECOVERY_EVENT_RECEIVER_ACCEPTED, 9, 41, 0, 301, &effects) ||
        effects.written != 0) return 7;
    if (!Apply(handle, SC_MEDIA_RECOVERY_EVENT_RECEIVER_OUTPUT, 9, 41, 0, 301, &effects) ||
        effects.written != 3 ||
        effects.values[0].type != SC_MEDIA_RECOVERY_EFFECT_CANCEL_TIMEOUT ||
        effects.values[1].type != SC_MEDIA_RECOVERY_EFFECT_RESUME_AUXILIARY ||
        effects.values[2].type != SC_MEDIA_RECOVERY_EFFECT_NOTIFY_RECOVERED) return 8;

    const std::uint64_t generation = 0xfedcba9876543210ULL;
    const std::uint64_t recovery_id = 0xffffffff00000001ULL;
    const std::uint64_t source_frame_id = 0x89abcdefULL;
    std::vector<std::uint8_t> encoded;
    if (recovery::EncodeWire(SC_MEDIA_RECOVERY_WIRE_ANCHOR, generation, recovery_id,
                             source_frame_id, &encoded) != SC_OK || encoded.empty()) return 9;
    ScMediaRecoveryWireV1 decoded{};
    if (recovery::DecodeWire(encoded.data(), encoded.size(), &decoded) != SC_OK ||
        decoded.message_type != SC_MEDIA_RECOVERY_WIRE_ANCHOR || decoded.generation != generation ||
        decoded.recovery_id != recovery_id || decoded.source_frame_id != source_frame_id) return 10;
    if (recovery::DecodeWire(encoded.data(), encoded.size() - 1, &decoded) == SC_OK) return 11;

    return recovery::Free(handle) == SC_OK ? 0 : 12;
}
