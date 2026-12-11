#include "AndroidReceiverPresentationBridge.h"

#include <cassert>
#include <cstdio>

namespace presentation = superconnect::android_receiver_presentation;

namespace {

presentation::Event Fact(std::uint32_t type, std::uint64_t generation = 0) {
    presentation::Event event{};
    event.type = type;
    event.generation = generation;
    return event;
}

ScReceiverPresentationUpdateV1 Apply(presentation::Handle* handle,
                                     const presentation::Event& event) {
    ScReceiverPresentationUpdateV1 update{};
    assert(presentation::Apply(handle, event, &update) == SC_OK);
    assert(update.struct_size == sizeof(update));
    assert(update.api_version == SC_API_VERSION_V1);
    return update;
}

}  // namespace

int main() {
    assert(sc_android_receiver_presentation_active_marker_v1() == SC_API_VERSION_V1);
    presentation::Handle* handle = nullptr;
    assert(presentation::New(true, &handle) == SC_OK && handle != nullptr);

    auto update = Apply(handle, Fact(SC_RECEIVER_PRESENTATION_EVENT_LISTENER_LISTENING));
    assert(update.accepted == 1);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_LISTENING);
    assert(update.snapshot.control == SC_RECEIVER_PRESENTATION_CONTROL_LOCAL);

    update = Apply(handle, Fact(SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_ACCEPTED, 41));
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_AUTHENTICATING);
    update = Apply(handle, Fact(SC_RECEIVER_PRESENTATION_EVENT_ADMISSION_AUTHENTICATED, 41));
    auto capability = Fact(SC_RECEIVER_PRESENTATION_EVENT_CAPABILITY_COMMITTED, 41);
    capability.first = SC_RECEIVER_PRESENTATION_PROJECTION_MIRROR;
    update = Apply(handle, capability);
    assert(update.snapshot.projection == SC_RECEIVER_PRESENTATION_PROJECTION_MIRROR);
    update = Apply(handle, Fact(SC_RECEIVER_PRESENTATION_EVENT_SESSION_READY, 41));
    auto configured = Fact(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_CONFIGURED, 41);
    configured.first = 2880;
    configured.second = 1920;
    update = Apply(handle, configured);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_AWAITING_ANCHOR);

    auto progress = Fact(SC_RECEIVER_PRESENTATION_EVENT_MEDIA_PROGRESS, 41);
    progress.first = SC_RECEIVER_PROGRESS_PHASE_ACTIVE;
    progress.second = SC_RECEIVER_PROGRESS_BOTTLENECK_NONE;
    progress.revision = 1;
    update = Apply(handle, progress);
    assert(update.snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_STREAMING);
    assert(update.snapshot.progress_revision == 1);
    update = Apply(handle, Fact(SC_RECEIVER_PRESENTATION_EVENT_INPUT_REMOTE, 41));
    assert(update.snapshot.control == SC_RECEIVER_PRESENTATION_CONTROL_REMOTE);

    auto stale = Fact(SC_RECEIVER_PRESENTATION_EVENT_SESSION_FAILED, 40);
    update = Apply(handle, stale);
    assert(update.accepted == 0);
    assert(update.rejection == SC_RECEIVER_PRESENTATION_REJECT_STALE_GENERATION);

    ScReceiverPresentationSnapshotV1 snapshot{};
    assert(presentation::Snapshot(handle, &snapshot) == SC_OK);
    assert(snapshot.generation == 41 && snapshot.phase == SC_RECEIVER_PRESENTATION_PHASE_STREAMING);
    assert(presentation::Free(handle) == SC_OK);
    std::puts("PASS: Android active Rust receiver presentation bridge");
    return 0;
}
