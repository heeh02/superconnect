#include "win/windows_receiver_server.hpp"

#ifdef _WIN32

#include <chrono>
#include <limits>

namespace superconnect {

std::uint64_t WindowsReceiverServer::allocate_owner() noexcept {
    const auto owner = nextOwner_;
    if (owner == 0) return 0;
    nextOwner_ = owner == std::numeric_limits<std::uint64_t>::max() ? 0 : owner + 1;
    return owner;
}

WindowsReceiverServer::AdmissionOutcome WindowsReceiverServer::apply_admission(
    std::uint32_t kind,
    std::uint64_t owner,
    std::uint64_t token
) {
    RustAdmissionEffects effects;
    if (admission_.apply(kind, owner, token, effects) != SC_OK) {
        log("Rust admission event failed; connection fails closed");
        return {};
    }
    auto outcome = execute_admission_effects(effects);
    outcome.applied = true;
    return outcome;
}

WindowsReceiverServer::AdmissionOutcome WindowsReceiverServer::execute_admission_effects(
    const RustAdmissionEffects& effects
) {
    AdmissionOutcome outcome;
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        switch (effect.kind) {
        case SC_ADMISSION_EFFECT_ARM_TIMER:
            timerOwner_ = effect.owner;
            timerToken_ = effect.token;
            timerDeadline_ = std::chrono::steady_clock::now()
                + std::chrono::milliseconds(effect.timeout_ms);
            break;
        case SC_ADMISSION_EFFECT_CANCEL_TIMER:
            if (timerOwner_ == effect.owner && timerToken_ == effect.token) {
                timerOwner_ = 0;
                timerToken_ = 0;
                timerDeadline_ = {};
            }
            break;
        case SC_ADMISSION_EFFECT_CLAIM:
            outcome.claimed = true;
            break;
        case SC_ADMISSION_EFFECT_REJECT_BUSY:
        case SC_ADMISSION_EFFECT_REJECT_CAPACITY:
            outcome.rejected = true;
            break;
        case SC_ADMISSION_EFFECT_CLOSE:
            outcome.closeRequested = true;
            break;
        case SC_ADMISSION_EFFECT_PENDING_RELEASED:
            if (timerOwner_ == effect.owner) {
                timerOwner_ = 0;
                timerToken_ = 0;
                timerDeadline_ = {};
            }
            outcome.pendingReleased = true;
            break;
        case SC_ADMISSION_EFFECT_ACTIVE_RELEASED:
            outcome.activeReleased = true;
            break;
        default:
            log("Rust admission returned an unknown effect; connection fails closed");
            outcome.rejected = true;
            outcome.closeRequested = true;
            break;
        }
    }
    return outcome;
}

bool WindowsReceiverServer::begin_admission(std::uint64_t owner) {
    const auto outcome = apply_admission(SC_ADMISSION_EVENT_ACCEPTED, owner);
    return outcome.applied && !outcome.rejected && !outcome.closeRequested;
}

bool WindowsReceiverServer::pairing_prompt(std::uint64_t owner) {
    const auto outcome = apply_admission(SC_ADMISSION_EVENT_PAIRING_PROMPT, owner);
    const bool admitted = outcome.applied && !outcome.rejected && !outcome.closeRequested;
    if (admitted) present(ReceiverPresentationFact::admissionAwaitingApproval, owner);
    return admitted;
}

bool WindowsReceiverServer::claim_admission(std::uint64_t owner) {
    const auto outcome = apply_admission(SC_ADMISSION_EVENT_AUTHENTICATED, owner);
    return outcome.applied && outcome.claimed && !outcome.rejected && !outcome.closeRequested;
}

bool WindowsReceiverServer::handshake_timed_out(std::uint64_t owner) {
    if (timerOwner_ != owner || timerToken_ == 0
        || std::chrono::steady_clock::now() < timerDeadline_) {
        return false;
    }
    const auto token = timerToken_;
    const auto outcome = apply_admission(SC_ADMISSION_EVENT_TIMED_OUT, owner, token);
    return !outcome.applied || outcome.closeRequested;
}

void WindowsReceiverServer::release_admission(std::uint64_t owner) {
    const auto outcome = apply_admission(SC_ADMISSION_EVENT_CLOSED, owner);
    if (!outcome.applied) {
        shutdown_stream(clientStream_.load());
        return;
    }
    if (outcome.pendingReleased) {
        return;
    }
    if (!outcome.activeReleased) return;
    {
        std::scoped_lock lock(sessionMutex_);
        session_.reset();
    }
}

}  // namespace superconnect

#endif
