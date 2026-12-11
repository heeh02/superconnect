#include "core/rust_admission.hpp"
#include "SessionAdmissionVectors.generated.h"

#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <map>
#include <string_view>
#include <vector>

namespace {

using superconnect::RustAdmission;
using superconnect::RustAdmissionEffects;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

bool same_projected(
    const ScAdmissionEffectV1& actual,
    const SharedAdmissionAction& expected
) {
    return actual.kind == expected.kind
        && actual.timer_kind == expected.timerKind
        && actual.owner == expected.owner
        && actual.timeout_ms == expected.timeoutMs;
}

void shared_vectors_drive_the_product_adapter() {
    require(sc_windows_admission_active_marker_v1() == 1,
            "product admission marker is linked from the Rust-backed adapter");
    for (const auto& test : kSharedAdmissionCases) {
        RustAdmission admission(kSharedAdmissionMaxPending);
        require(admission.available(), "Rust admission handle opens");
        std::map<std::uint64_t, std::uint64_t> latestTokens;
        std::vector<ScAdmissionEffectV1> projected;
        for (std::size_t index = 0; index < test.eventCount; ++index) {
            const auto event = test.events[index];
            const auto token = event.kind == SC_ADMISSION_EVENT_TIMED_OUT
                ? latestTokens[event.owner]
                : 0;
            RustAdmissionEffects effects;
            require(
                admission.apply(event.kind, event.owner, token, effects) == SC_OK,
                "shared admission event applies"
            );
            for (std::size_t effectIndex = 0; effectIndex < effects.count; ++effectIndex) {
                const auto& effect = effects.values[effectIndex];
                if (effect.kind == SC_ADMISSION_EFFECT_ARM_TIMER) {
                    latestTokens[effect.owner] = effect.token;
                }
                if (effect.kind == SC_ADMISSION_EFFECT_ARM_TIMER
                    || effect.kind == SC_ADMISSION_EFFECT_CLAIM
                    || effect.kind == SC_ADMISSION_EFFECT_REJECT_BUSY
                    || effect.kind == SC_ADMISSION_EFFECT_REJECT_CAPACITY
                    || effect.kind == SC_ADMISSION_EFFECT_CLOSE) {
                    projected.push_back(effect);
                }
            }
        }
        require(projected.size() == test.actionCount, "shared action count");
        for (std::size_t index = 0; index < projected.size(); ++index) {
            require(same_projected(projected[index], test.actions[index]), "shared action value");
        }
        ScAdmissionSnapshotV1 snapshot{};
        require(admission.snapshot(snapshot) == SC_OK, "shared snapshot succeeds");
        require(snapshot.active_owner == test.activeOwner, "shared active owner");
        require(snapshot.pending_count == test.pendingCount, "shared pending count");
    }
}

void stale_timer_and_typed_release_are_fail_closed() {
    RustAdmission admission(2);
    RustAdmissionEffects effects;
    require(admission.apply(SC_ADMISSION_EVENT_ACCEPTED, 11, 0, effects) == SC_OK,
            "first owner accepted");
    require(effects.count == 1 && effects.values[0].kind == SC_ADMISSION_EFFECT_ARM_TIMER,
            "authentication timer armed");
    const auto staleToken = effects.values[0].token;

    require(admission.apply(SC_ADMISSION_EVENT_PAIRING_PROMPT, 11, 0, effects) == SC_OK,
            "pairing prompt applies");
    require(effects.count == 2
                && effects.values[0].kind == SC_ADMISSION_EFFECT_CANCEL_TIMER
                && effects.values[1].kind == SC_ADMISSION_EFFECT_ARM_TIMER,
            "pairing prompt replaces timer");
    const auto currentToken = effects.values[1].token;
    require(currentToken != staleToken, "replacement timer has a fresh token");

    require(admission.apply(SC_ADMISSION_EVENT_TIMED_OUT, 11, staleToken, effects) == SC_OK,
            "stale timer callback is accepted as an event");
    require(effects.count == 0, "stale timer cannot close current owner");

    require(admission.apply(SC_ADMISSION_EVENT_ACCEPTED, 22, 0, effects) == SC_OK,
            "second owner accepted while first pending");
    require(admission.apply(SC_ADMISSION_EVENT_AUTHENTICATED, 11, 0, effects) == SC_OK,
            "first winner claims active slot");
    require(effects.count == 2 && effects.values[1].kind == SC_ADMISSION_EFFECT_CLAIM,
            "winner claim is explicit");

    require(admission.apply(SC_ADMISSION_EVENT_CLOSED, 22, 0, effects) == SC_OK,
            "pending close applies");
    require(effects.count == 2
                && effects.values[1].kind == SC_ADMISSION_EFFECT_PENDING_RELEASED,
            "pending release is typed");
    ScAdmissionSnapshotV1 snapshot{};
    require(admission.snapshot(snapshot) == SC_OK && snapshot.active_owner == 11,
            "pending close keeps active owner");

    require(admission.apply(SC_ADMISSION_EVENT_CLOSED, 11, 0, effects) == SC_OK,
            "active close applies");
    require(effects.count == 1
                && effects.values[0].kind == SC_ADMISSION_EFFECT_ACTIVE_RELEASED,
            "active release is typed");
    require(admission.apply(SC_ADMISSION_EVENT_TIMED_OUT, 11, currentToken, effects) == SC_OK,
            "late timer callback applies");
    require(effects.count == 0, "late timer cannot revive or release owner");
}

}  // namespace

int main() {
    shared_vectors_drive_the_product_adapter();
    stale_timer_and_typed_release_are_fail_closed();
    std::cout << "Windows active Rust admission tests passed\n";
    return 0;
}
