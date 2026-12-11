#include "CoreReceiverPresentationActiveBridge.h"

#include <cassert>
#include <cstdio>

namespace {

ScReceiverPresentationEventV1 Event(std::uint32_t type, std::uint64_t generation = 0) {
    ScReceiverPresentationEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.generation = generation;
    return event;
}

ScReceiverPresentationUpdateV1 Apply(
    superconnect::receiver_presentation::ReceiverPresentationOwner& owner,
    const ScReceiverPresentationEventV1& event) {
    ScReceiverPresentationUpdateV1 update{};
    assert(owner.Apply(event, &update) == SC_OK);
    assert(update.struct_size == sizeof(update));
    assert(update.api_version == SC_API_VERSION_V1);
    return update;
}

}  // namespace

int main() {
    assert(sc_harmony_receiver_presentation_active_marker_v1() == SC_API_VERSION_V1);
    ScReceiverPresentationConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.input_return_supported = 1;
    config.initial_control = SC_RECEIVER_PRESENTATION_CONTROL_UNAVAILABLE;
    superconnect::receiver_presentation::ReceiverPresentationOwner owner(config);
    assert(owner.IsOpen());

    auto update = Apply(owner, Event(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING));
    assert(update.accepted == 1);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_LISTENING);
    assert((update.snapshot.flags & SC_RECEIVER_PRESENTATION_FLAG_LISTENER_READY) != 0);

    update = Apply(owner, Event(SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED, 7));
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_AUTHENTICATING);
    auto configured = Event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED, 7);
    configured.first = 2880;
    configured.second = 1920;
    update = Apply(owner, configured);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_AWAITING_ANCHOR);
    update = Apply(owner, Event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_ANCHOR_DECODED, 7));
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_STREAMING);
    assert((update.snapshot.flags & SC_RECEIVER_PRESENTATION_FLAG_SHOWS_VIDEO) != 0);
    update = Apply(owner, Event(SC_RECEIVER_PRESENTATION_EVENT_INPUT_REMOTE, 7));
    assert(update.snapshot.control == SC_RECEIVER_PRESENTATION_CONTROL_REMOTE);

    update = Apply(owner, Event(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_FAILED, 6));
    assert(update.accepted == 0);
    assert(update.rejection == SC_RECEIVER_PRESENTATION_REJECT_STALE_GENERATION);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_STREAMING);

    const auto snapshot = owner.Snapshot();
    assert(snapshot.struct_size == sizeof(snapshot));
    assert(snapshot.generation == 7);
    assert(owner.Close() == SC_OK);
    assert(owner.Close() == SC_OK);
    std::puts("PASS: Harmony active Rust receiver presentation bridge");
    return 0;
}
