#include "CoreUdpVideoActiveBridge.h"

namespace superconnect::udp_video {

ReassemblerOwner::ReassemblerOwner() {
    if (sc_udp_video_reassembler_new_v1(&handle_) != SC_OK) handle_ = nullptr;
}

ReassemblerOwner::~ReassemblerOwner() { Close(); }

bool ReassemblerOwner::IsOpen() const { return handle_ != nullptr; }

void ReassemblerOwner::Close() {
    ScUdpVideoReassemblerV1* current = handle_;
    handle_ = nullptr;
    if (current != nullptr) (void)sc_udp_video_reassembler_free_v1(current);
}

ScStatus ReassemblerOwner::Reset() {
    return handle_ == nullptr ? SC_INVALID_ARGUMENT : sc_udp_video_reassembler_reset_v1(handle_);
}

ScStatus ReassemblerOwner::PrepareEpoch(std::uint32_t epoch, bool hasFirstSequence,
                                        std::uint32_t firstSequence) {
    return handle_ == nullptr
        ? SC_INVALID_ARGUMENT
        : sc_udp_video_reassembler_prepare_epoch_v1(
              handle_, epoch, hasFirstSequence ? 1U : 0U, firstSequence);
}

ScStatus ReassemblerOwner::ActivateEpoch(std::uint32_t* activated) {
    return handle_ == nullptr
        ? SC_INVALID_ARGUMENT
        : sc_udp_video_reassembler_activate_epoch_v1(handle_, activated);
}

ScStatus ReassemblerOwner::Ingest(const std::uint8_t* bytes, std::size_t length,
                                  std::uint32_t* kind) {
    return handle_ == nullptr
        ? SC_INVALID_ARGUMENT
        : sc_udp_video_reassembler_ingest_v1(handle_, bytes, length, kind);
}

ScStatus ReassemblerOwner::NextFrame(ScUdpVideoBytesViewV1* output) {
    return handle_ == nullptr
        ? SC_INVALID_ARGUMENT
        : sc_udp_video_reassembler_next_frame_v1(handle_, output);
}

ScStatus ReassemblerOwner::State(ScUdpVideoStateV1* output) const {
    return handle_ == nullptr
        ? SC_INVALID_ARGUMENT
        : sc_udp_video_reassembler_state_v1(handle_, output);
}

bool ReassemblerOwner::RuntimeAvailable() {
    ScUdpVideoReassemblerV1* handle = nullptr;
    if (sc_udp_video_reassembler_new_v1(&handle) != SC_OK || handle == nullptr) return false;
    return sc_udp_video_reassembler_free_v1(handle) == SC_OK;
}

} // namespace superconnect::udp_video
