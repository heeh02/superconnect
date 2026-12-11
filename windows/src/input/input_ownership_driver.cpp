#include "input/input_ownership_driver.hpp"

#include <limits>
#include <utility>

namespace superconnect {

InputOwnershipDriver::InputOwnershipDriver(
    InputOwnershipDriverCallbacks callbacks,
    std::uint64_t firstActionId
) noexcept : core_(firstActionId), callbacks_(std::move(callbacks)) {}

bool InputOwnershipDriver::available() const noexcept {
    return core_.available() && sc_windows_input_ownership_active_marker_v1() == 1;
}

void InputOwnershipDriver::begin(std::uint64_t generation) {
    if (generation == 0 || !available()) return;
    submit({.type = SC_INPUT_OWNERSHIP_EVENT_BEGIN, .generation = generation});
}

bool InputOwnershipDriver::route_input(InputOwnershipKind kind) {
    if (state_ != InputOwnershipState::remote || generation_ == 0 || dispatching_) return false;
    const auto sequence = nextInputSequence_;
    nextInputSequence_ = sequence == std::numeric_limits<std::uint64_t>::max()
        ? 1 : sequence + 1;
    bool forwarded = false;
    submit({
        .type = SC_INPUT_OWNERSHIP_EVENT_INPUT,
        .value = static_cast<std::uint32_t>(kind),
        .generation = generation_,
        .sequence = sequence,
    }, &forwarded);
    return forwarded;
}

void InputOwnershipDriver::escape(std::string reason) {
    const auto type = state_ == InputOwnershipState::arming
        ? SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED
        : SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE;
    release_event(type, generation_, std::move(reason));
}

void InputOwnershipDriver::release_requested(std::string reason) {
    release_event(SC_INPUT_OWNERSHIP_EVENT_RELEASE_REQUESTED, generation_, std::move(reason));
}

void InputOwnershipDriver::connection_lost(std::uint64_t generation, std::string reason) {
    release_event(SC_INPUT_OWNERSHIP_EVENT_CONNECTION_LOST, generation, std::move(reason));
}

void InputOwnershipDriver::driver_ready(std::uint64_t generation, std::uint64_t driverId) {
    submit({
        .type = SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY,
        .generation = generation,
        .driverOperationId = driverId,
    });
}

void InputOwnershipDriver::driver_failed(std::uint64_t generation, std::uint64_t driverId) {
    if (generation == generation_ && releaseReason_.empty()) releaseReason_ = "driver_failed";
    submit({
        .type = SC_INPUT_OWNERSHIP_EVENT_DRIVER_FAILED,
        .generation = generation,
        .driverOperationId = driverId,
    });
}

void InputOwnershipDriver::driver_released(
    std::uint64_t generation,
    std::uint64_t driverId
) {
    submit({
        .type = SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED,
        .generation = generation,
        .driverOperationId = driverId,
    });
}

void InputOwnershipDriver::reset_send_settled(
    std::uint64_t generation,
    std::uint64_t resetId,
    bool transportAvailable
) {
    submit({
        .type = SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED,
        .value = static_cast<std::uint32_t>(transportAvailable
            ? SC_INPUT_OWNERSHIP_RESET_SENT
            : SC_INPUT_OWNERSHIP_RESET_TRANSPORT_UNAVAILABLE),
        .generation = generation,
        .remoteResetId = resetId,
    });
}

void InputOwnershipDriver::release_event(
    std::uint32_t type,
    std::uint64_t generation,
    std::string reason
) {
    if (generation == 0) return;
    if (generation == generation_
        && (state_ == InputOwnershipState::arming || state_ == InputOwnershipState::remote)) {
        releaseReason_ = std::move(reason);
    }
    submit({.type = type, .generation = generation});
}

void InputOwnershipDriver::submit(RustInputOwnershipEvent event, bool* forwarded) {
    if (!available() || event.generation == 0 || failedClosed_) return;
    pending_.push_back({event, forwarded});
    if (!dispatching_) drain();
}

void InputOwnershipDriver::drain() {
    dispatching_ = true;
    while (!pending_.empty() && !failedClosed_) {
        auto current = pending_.front();
        pending_.pop_front();
        RustInputOwnershipEffectBatch effects;
        if (core_.apply(current.event, effects) != SC_OK) {
            fail_closed(current.event.generation);
            break;
        }
        execute(effects, current.forwarded);
    }
    dispatching_ = false;
}

void InputOwnershipDriver::execute(
    const RustInputOwnershipEffectBatch& effects,
    bool* forwarded
) {
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        switch (effect.type) {
        case SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER:
            activeDriverId_ = effect.driver_operation_id;
            if (callbacks_.installDriver) {
                callbacks_.installDriver(effect.generation, effect.driver_operation_id);
            } else {
                driver_failed(effect.generation, effect.driver_operation_id);
            }
            break;
        case SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT:
            if (forwarded != nullptr) *forwarded = true;
            break;
        case SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET:
            if (callbacks_.sendRemoteReset) {
                callbacks_.sendRemoteReset(
                    effect.generation,
                    effect.remote_reset_id,
                    releaseReason_.empty() ? std::string_view("release") : releaseReason_
                );
            } else {
                reset_send_settled(effect.generation, effect.remote_reset_id, false);
            }
            break;
        case SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER:
            if (callbacks_.releaseDriver) {
                callbacks_.releaseDriver(effect.generation, effect.driver_operation_id);
            } else {
                driver_released(effect.generation, effect.driver_operation_id);
            }
            break;
        case SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED:
            state_ = static_cast<InputOwnershipState>(effect.value);
            generation_ = state_ == InputOwnershipState::local ? 0 : effect.generation;
            if (state_ == InputOwnershipState::arming) nextInputSequence_ = 1;
            if (state_ == InputOwnershipState::local) {
                activeDriverId_ = 0;
                releaseReason_.clear();
            }
            if (callbacks_.ownershipChanged) {
                callbacks_.ownershipChanged(effect.generation, state_);
            }
            break;
        case SC_INPUT_OWNERSHIP_EFFECT_FATAL:
            if (callbacks_.fatal) callbacks_.fatal(effect.generation, effect.value);
            break;
        default:
            fail_closed(effect.generation);
            return;
        }
    }
}

void InputOwnershipDriver::fail_closed(std::uint64_t generation) {
    if (failedClosed_) return;
    failedClosed_ = true;
    pending_.clear();
    if (activeDriverId_ != 0 && callbacks_.releaseDriver) {
        callbacks_.releaseDriver(generation_, activeDriverId_);
    }
    state_ = InputOwnershipState::local;
    generation_ = 0;
    activeDriverId_ = 0;
    releaseReason_.clear();
    core_.close();
    if (callbacks_.ownershipChanged) {
        callbacks_.ownershipChanged(generation, InputOwnershipState::local);
    }
    if (callbacks_.fatal) callbacks_.fatal(generation, 0);
}

}  // namespace superconnect
