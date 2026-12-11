#include "CoreAdmissionActiveBridge.h"
#include "SessionAdmissionVectors.generated.h"

#include <array>
#include <cinttypes>
#include <cstdio>
#include <map>
#include <vector>

namespace {

using superconnect::admission::AdmissionOwner;
using superconnect::admission::EffectBatch;

bool SameProjected(const ScAdmissionEffectV1& actual,
                   const SharedAdmissionAction& expected) {
    return actual.kind == expected.kind &&
           actual.timer_kind == expected.timerKind &&
           actual.owner == expected.owner &&
           actual.timeout_ms == expected.timeoutMs;
}

bool ReplaysSharedVectors() {
    for (const auto& test : kSharedAdmissionCases) {
        AdmissionOwner admission(kSharedAdmissionMaxPending);
        if (!admission.IsOpen()) return false;
        std::map<uint64_t, uint64_t> latestTokens;
        std::vector<ScAdmissionEffectV1> projected;
        for (std::size_t eventIndex = 0; eventIndex < test.eventCount;
             ++eventIndex) {
            const auto event = test.events[eventIndex];
            const uint64_t token = event.kind == SC_ADMISSION_EVENT_TIMED_OUT
                ? latestTokens[event.owner]
                : 0;
            EffectBatch effects;
            if (admission.Apply(event.kind, event.owner, token, &effects) !=
                SC_OK) {
                std::fprintf(stderr, "shared admission apply failed: %s\n",
                             test.name);
                return false;
            }
            for (std::size_t effectIndex = 0;
                 effectIndex < effects.count; ++effectIndex) {
                const auto& effect = effects.values[effectIndex];
                if (effect.kind == SC_ADMISSION_EFFECT_ARM_TIMER) {
                    latestTokens[effect.owner] = effect.token;
                }
                if (effect.kind == SC_ADMISSION_EFFECT_ARM_TIMER ||
                    effect.kind == SC_ADMISSION_EFFECT_CLAIM ||
                    effect.kind == SC_ADMISSION_EFFECT_REJECT_BUSY ||
                    effect.kind == SC_ADMISSION_EFFECT_REJECT_CAPACITY ||
                    effect.kind == SC_ADMISSION_EFFECT_CLOSE) {
                    projected.push_back(effect);
                }
            }
        }
        if (projected.size() != test.actionCount) {
            std::fprintf(stderr, "shared admission action count: %s\n",
                         test.name);
            return false;
        }
        for (std::size_t index = 0; index < projected.size(); ++index) {
            if (!SameProjected(projected[index], test.actions[index])) {
                std::fprintf(stderr, "shared admission action mismatch: %s\n",
                             test.name);
                return false;
            }
        }
        ScAdmissionSnapshotV1 snapshot{};
        if (admission.Snapshot(&snapshot) != SC_OK ||
            snapshot.active_owner != test.activeOwner ||
            snapshot.pending_count != test.pendingCount) {
            std::fprintf(stderr, "shared admission snapshot mismatch: %s\n",
                         test.name);
            return false;
        }
    }
    return true;
}

bool ActiveAndPendingReleaseAreDistinct() {
    AdmissionOwner admission(4);
    EffectBatch effects;
    if (admission.Apply(SC_ADMISSION_EVENT_ACCEPTED, 1, 0, &effects) != SC_OK ||
        admission.Apply(SC_ADMISSION_EVENT_ACCEPTED, 2, 0, &effects) != SC_OK ||
        admission.Apply(SC_ADMISSION_EVENT_AUTHENTICATED, 1, 0, &effects) !=
            SC_OK ||
        admission.Apply(SC_ADMISSION_EVENT_CLOSED, 2, 0, &effects) != SC_OK ||
        effects.count != 2 ||
        effects.values[0].kind != SC_ADMISSION_EFFECT_CANCEL_TIMER ||
        effects.values[1].kind != SC_ADMISSION_EFFECT_PENDING_RELEASED) {
        return false;
    }
    ScAdmissionSnapshotV1 snapshot{};
    if (admission.Snapshot(&snapshot) != SC_OK || snapshot.active_owner != 1 ||
        snapshot.pending_count != 0) {
        return false;
    }
    if (admission.Apply(SC_ADMISSION_EVENT_CLOSED, 1, 0, &effects) != SC_OK ||
        effects.count != 1 ||
        effects.values[0].kind != SC_ADMISSION_EFFECT_ACTIVE_RELEASED) {
        return false;
    }
    return admission.Apply(SC_ADMISSION_EVENT_CLOSED, 1, 0, &effects) ==
               SC_OK &&
           effects.count == 0;
}

bool StaleTimerCannotReleaseReplacement() {
    AdmissionOwner admission(1);
    EffectBatch effects;
    if (admission.Apply(SC_ADMISSION_EVENT_ACCEPTED, 7, 0, &effects) != SC_OK ||
        effects.count != 1) {
        return false;
    }
    const uint64_t oldToken = effects.values[0].token;
    if (admission.Apply(SC_ADMISSION_EVENT_PAIRING_PROMPT, 7, 0, &effects) !=
            SC_OK ||
        effects.count != 2 ||
        effects.values[1].kind != SC_ADMISSION_EFFECT_ARM_TIMER) {
        return false;
    }
    const uint64_t replacementToken = effects.values[1].token;
    if (oldToken == replacementToken ||
        admission.Apply(SC_ADMISSION_EVENT_TIMED_OUT, 7, oldToken,
                        &effects) != SC_OK ||
        effects.count != 0) {
        return false;
    }
    if (admission.Apply(SC_ADMISSION_EVENT_TIMED_OUT, 7, replacementToken,
                        &effects) != SC_OK ||
        effects.count != 2) {
        return false;
    }
    return effects.values[0].kind == SC_ADMISSION_EFFECT_CLOSE &&
           effects.values[1].kind == SC_ADMISSION_EFFECT_PENDING_RELEASED;
}

} // namespace

int main() {
    if (!ReplaysSharedVectors() || !ActiveAndPendingReleaseAreDistinct() ||
        !StaleTimerCannotReleaseReplacement()) {
        return 1;
    }
    std::puts("Harmony active Rust admission: shared traces + regressions passed");
    return 0;
}
