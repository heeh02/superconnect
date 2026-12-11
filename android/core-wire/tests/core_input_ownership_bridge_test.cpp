#include "AndroidInputOwnershipBridge.h"

#include <array>
#include <cstdint>

namespace ownership = superconnect::android_input_ownership;

namespace {

ownership::Event Event(std::uint32_t type, std::uint64_t generation) {
    ownership::Event event{};
    event.type = type;
    event.generation = generation;
    return event;
}

bool HasEffect(const ownership::Effects& effects, std::uint32_t type,
               std::uint64_t generation, std::uint64_t identifier = 0) {
    for (std::size_t index = 0; index < effects.written; ++index) {
        const auto& effect = effects.values[index];
        if (effect.type != type || effect.generation != generation) continue;
        if (identifier == 0 || effect.driver_operation_id == identifier ||
            effect.remote_reset_id == identifier || effect.sequence == identifier) {
            return true;
        }
    }
    return false;
}

bool ApplyOk(ownership::Handle* handle, const ownership::Event& event,
             ownership::Effects* effects) {
    return ownership::Apply(handle, event, effects) == SC_OK;
}

}  // namespace

int main() {
    if (sc_android_input_ownership_active_marker_v1() != SC_API_VERSION_V1) return 1;

    ownership::Handle* handle = nullptr;
    if (ownership::New(10, &handle) != SC_OK || handle == nullptr) return 2;

    ownership::Effects effects{};
    if (!ApplyOk(handle, Event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 7), &effects) ||
        effects.written != 2 ||
        !HasEffect(effects, SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER, 7, 10) ||
        !HasEffect(effects, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED, 7)) {
        return 3;
    }

    auto ready = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 7);
    ready.driver_operation_id = 10;
    if (!ApplyOk(handle, ready, &effects) || effects.written != 1 ||
        effects.values[0].type != SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED ||
        effects.values[0].value != SC_INPUT_OWNERSHIP_STATE_REMOTE) {
        return 4;
    }

    auto input = Event(SC_INPUT_OWNERSHIP_EVENT_INPUT, 7);
    input.value = SC_INPUT_OWNERSHIP_KIND_KEY;
    input.sequence = 1;
    if (!ApplyOk(handle, input, &effects) || effects.written != 1 ||
        !HasEffect(effects, SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT, 7, 1)) {
        return 5;
    }

    // An old connection callback cannot release the current owner.
    if (!ApplyOk(handle, Event(SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST, 6), &effects) ||
        effects.written != 0) {
        return 6;
    }

    if (!ApplyOk(handle, Event(SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE, 7), &effects) ||
        effects.written != 3 ||
        !HasEffect(effects, SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET, 7, 11) ||
        !HasEffect(effects, SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER, 7, 10)) {
        return 7;
    }

    auto stale_release = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED, 6);
    stale_release.driver_operation_id = 10;
    if (!ApplyOk(handle, stale_release, &effects) || effects.written != 0) return 8;

    auto reset = Event(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, 7);
    reset.value = SC_INPUT_OWNERSHIP_RESET_SENT;
    reset.remote_reset_id = 11;
    if (!ApplyOk(handle, reset, &effects) || effects.written != 0) return 9;

    auto released = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED, 7);
    released.driver_operation_id = 10;
    if (!ApplyOk(handle, released, &effects) || effects.written != 1 ||
        effects.values[0].type != SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED ||
        effects.values[0].value != SC_INPUT_OWNERSHIP_STATE_LOCAL) {
        return 10;
    }

    ScInputOwnershipSnapshotV1 snapshot{};
    if (ownership::Snapshot(handle, &snapshot) != SC_OK ||
        snapshot.state != SC_INPUT_OWNERSHIP_STATE_LOCAL ||
        snapshot.active_generation != 0) {
        return 11;
    }
    return ownership::Free(handle) == SC_OK ? 0 : 12;
}
