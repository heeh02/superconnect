#include "CoreInputOwnershipActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstdio>

namespace {

using superconnect::input_ownership::InputOwnershipOwner;

int failures = 0;

void Check(bool condition, const char* message) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", message);
        ++failures;
    }
}

ScInputOwnershipConfigV1 Config() {
    ScInputOwnershipConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.first_action_id = 10;
    return config;
}

ScInputOwnershipEventV1 Event(std::uint32_t type, std::uint64_t generation) {
    ScInputOwnershipEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.generation = generation;
    return event;
}

struct Batch {
    std::array<ScInputOwnershipEffectV1, SC_INPUT_OWNERSHIP_MAX_EFFECTS> effects{};
    std::uint32_t count = 0;
};

Batch Apply(InputOwnershipOwner& owner, const ScInputOwnershipEventV1& event) {
    Batch batch;
    Check(owner.Apply(event, batch.effects.data(), batch.effects.size(), &batch.count) == SC_OK,
          "ownership apply succeeds");
    Check(batch.count <= batch.effects.size(), "ownership effect count is bounded");
    return batch;
}

void Expect(const Batch& batch, std::size_t index, std::uint32_t type,
            std::uint32_t value = 0) {
    Check(index < batch.count, "expected ownership effect exists");
    if (index >= batch.count) return;
    Check(batch.effects[index].type == type, "ownership effect type");
    Check(batch.effects[index].value == value, "ownership effect value");
}

} // namespace

int main() {
    Check(sc_harmony_input_ownership_active_marker_v1() == SC_API_VERSION_V1,
          "active input ownership ABI marker");
    InputOwnershipOwner owner(Config());
    Check(owner.IsOpen(), "input ownership owner opened");

    const Batch begin = Apply(owner, Event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 7));
    Check(begin.count == 2, "begin emits install and arming");
    Expect(begin, 0, SC_INPUT_OWNERSHIP_EFFECT_INSTALL_DRIVER);
    Check(begin.effects[0].generation == 7 && begin.effects[0].driver_operation_id == 10,
          "install carries generation and operation identity");
    Expect(begin, 1, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED,
           SC_INPUT_OWNERSHIP_STATE_ARMING);

    auto stale_ready = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 8);
    stale_ready.driver_operation_id = 10;
    Check(Apply(owner, stale_ready).count == 0, "stale driver completion is ignored");

    auto ready = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_READY, 7);
    ready.driver_operation_id = 10;
    const Batch remote = Apply(owner, ready);
    Check(remote.count == 1, "matching driver completion changes ownership");
    Expect(remote, 0, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED,
           SC_INPUT_OWNERSHIP_STATE_REMOTE);

    auto input = Event(SC_INPUT_OWNERSHIP_EVENT_INPUT, 7);
    input.value = SC_INPUT_OWNERSHIP_KIND_POINTER;
    input.sequence = 1;
    const Batch forwarded = Apply(owner, input);
    Check(forwarded.count == 1, "remote input emits one forward effect");
    Expect(forwarded, 0, SC_INPUT_OWNERSHIP_EFFECT_FORWARD_INPUT,
           SC_INPUT_OWNERSHIP_KIND_POINTER);
    Check(forwarded.effects[0].sequence == 1, "forward preserves input sequence");
    Check(Apply(owner, input).count == 0, "duplicate input sequence is ignored");
    input.generation = 6;
    input.sequence = 2;
    Check(Apply(owner, input).count == 0, "stale-generation input is ignored");

    const Batch release = Apply(owner, Event(SC_INPUT_OWNERSHIP_EVENT_ESCAPE_GESTURE, 7));
    Check(release.count == 3, "local escape requests reset, release and state change");
    Expect(release, 0, SC_INPUT_OWNERSHIP_EFFECT_SEND_REMOTE_RESET);
    Check(release.effects[0].remote_reset_id == 11, "reset identity is core-owned");
    Expect(release, 1, SC_INPUT_OWNERSHIP_EFFECT_RELEASE_DRIVER);
    Expect(release, 2, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED,
           SC_INPUT_OWNERSHIP_STATE_RELEASING);

    auto reset = Event(SC_INPUT_OWNERSHIP_EVENT_RESET_SEND_SETTLED, 7);
    reset.value = SC_INPUT_OWNERSHIP_RESET_TRANSPORT_UNAVAILABLE;
    reset.remote_reset_id = 11;
    Check(Apply(owner, reset).count == 0,
          "transport-unavailable reset still waits for driver release");
    auto released = Event(SC_INPUT_OWNERSHIP_EVENT_DRIVER_RELEASED, 7);
    released.driver_operation_id = 10;
    const Batch local = Apply(owner, released);
    Check(local.count == 1, "release completion returns ownership local");
    Expect(local, 0, SC_INPUT_OWNERSHIP_EFFECT_OWNERSHIP_CHANGED,
           SC_INPUT_OWNERSHIP_STATE_LOCAL);
    Check(Apply(owner, released).count == 0, "late release callback is ignored");
    Check(Apply(owner, Event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 7)).count == 0,
          "a completed generation cannot be reused");
    Check(Apply(owner, Event(SC_INPUT_OWNERSHIP_EVENT_BEGIN, 8)).count == 2,
          "a fresh generation can re-arm after local pause");

    const ScInputOwnershipSnapshotV1 snapshot = owner.Snapshot();
    Check(snapshot.state == SC_INPUT_OWNERSHIP_STATE_ARMING &&
          snapshot.active_generation == 8, "snapshot comes from the Rust owner");
    Check(owner.Close() == SC_OK && !owner.IsOpen(), "input ownership owner closes once");
    Check(owner.Close() == SC_OK, "input ownership close is idempotent");

    if (failures == 0) std::puts("PASS: Harmony active Rust input ownership bridge");
    return failures == 0 ? 0 : 1;
}
