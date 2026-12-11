#include "CoreReceiverPresentationActiveBridge.h"

namespace superconnect::receiver_presentation {
namespace {

bool RuntimeAvailable() {
    ScReceiverPresentationUpdateV1 update{};
    update.struct_size = sizeof(update);
    update.api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_new_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_apply_v1(nullptr, nullptr, &update) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_snapshot_v1(nullptr, nullptr) == SC_INVALID_ARGUMENT &&
        sc_receiver_presentation_free_v1(nullptr) == SC_OK;
}

}  // namespace

ReceiverPresentationOwner::ReceiverPresentationOwner(
    const ScReceiverPresentationConfigV1& config) {
    if (RuntimeAvailable()) {
        (void)sc_receiver_presentation_new_v1(&config, &handle_);
    }
}

ReceiverPresentationOwner::~ReceiverPresentationOwner() {
    (void)Close();
}

bool ReceiverPresentationOwner::IsOpen() const {
    return handle_ != nullptr;
}

ScStatus ReceiverPresentationOwner::Apply(const ScReceiverPresentationEventV1& event,
                                          ScReceiverPresentationUpdateV1* update) {
    if (handle_ == nullptr || update == nullptr) return SC_INVALID_ARGUMENT;
    update->struct_size = sizeof(*update);
    update->api_version = SC_API_VERSION_V1;
    return sc_receiver_presentation_apply_v1(handle_, &event, update);
}

ScReceiverPresentationSnapshotV1 ReceiverPresentationOwner::Snapshot() const {
    ScReceiverPresentationSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || sc_receiver_presentation_snapshot_v1(handle_, &snapshot) != SC_OK) {
        return {};
    }
    return snapshot;
}

ScStatus ReceiverPresentationOwner::Close() {
    ScReceiverPresentationV1* handle = handle_;
    handle_ = nullptr;
    return handle == nullptr ? SC_OK : sc_receiver_presentation_free_v1(handle);
}

}  // namespace superconnect::receiver_presentation

extern "C" std::uint32_t sc_harmony_receiver_presentation_active_marker_v1(void) {
    return superconnect::receiver_presentation::RuntimeAvailable() ? SC_API_VERSION_V1 : 0;
}
