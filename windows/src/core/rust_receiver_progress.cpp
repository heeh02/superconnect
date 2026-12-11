#include "core/rust_receiver_progress.hpp"

namespace superconnect {

RustReceiverProgress::RustReceiverProgress(
    std::uint32_t maxTrackedFrames,
    std::uint64_t generation,
    std::uint64_t startedAtUs
) noexcept {
    ScReceiverProgressConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_tracked_frames = maxTrackedFrames;
    config.session_generation = generation;
    config.started_at_us = startedAtUs;
    if (sc_receiver_progress_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustReceiverProgress::~RustReceiverProgress() {
    close();
}

bool RustReceiverProgress::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustReceiverProgress::apply(
    const RustReceiverProgressEvent& input,
    ScReceiverProgressEffectV1& output
) noexcept {
    output = {};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;

    ScReceiverProgressEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.anchor = input.anchor ? 1U : 0U;
    event.fatal_reason = input.fatalReason;
    event.session_generation = input.generation;
    event.source_frame_id = input.sourceFrameId;
    event.observed_at_us = input.observedAtUs;
    return sc_receiver_progress_apply_v1(handle_, &event, &output);
}

ScStatus RustReceiverProgress::snapshot(
    std::uint64_t observedAtUs,
    ScReceiverProgressSnapshotV1& output
) const noexcept {
    output = {};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr || observedAtUs == 0) return SC_INVALID_ARGUMENT;
    return sc_receiver_progress_snapshot_v1(handle_, observedAtUs, &output);
}

void RustReceiverProgress::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_receiver_progress_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" SC_WINDOWS_RECEIVER_PROGRESS_EXPORT std::uint32_t
sc_windows_receiver_progress_active_marker_v1(void) {
    return 1;
}
