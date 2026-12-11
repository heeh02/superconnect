#include "AndroidMediaReceiverRecoveryBridge.h"

#include <cstdint>

namespace recovery = superconnect::android_media_receiver_recovery;

namespace {

recovery::Result Apply(
    recovery::Handle* handle,
    std::uint32_t type,
    std::uint32_t keyframe,
    std::uint64_t decoder_generation,
    std::uint64_t stream_epoch,
    std::uint64_t recovery_id,
    std::uint64_t source_frame_id
) {
    recovery::Result result{0xdeadbeefU, 0xdeadbeefU, UINT64_MAX, UINT64_MAX, UINT64_MAX, UINT64_MAX};
    const recovery::Event event{
        type, keyframe, decoder_generation, stream_epoch, recovery_id, source_frame_id,
    };
    if (recovery::Apply(handle, event, &result) != SC_OK) return {};
    return result;
}

bool Tuple(const recovery::Result& result, std::uint32_t kind, std::uint64_t decoder_generation,
           std::uint64_t stream_epoch, std::uint64_t recovery_id, std::uint64_t source_frame_id) {
    return result.kind == kind && result.decoder_generation == decoder_generation &&
        result.stream_epoch == stream_epoch && result.recovery_id == recovery_id &&
        result.source_frame_id == source_frame_id;
}

}  // namespace

int main() {
    if (recovery::Marker() != SC_API_VERSION_V1) return 1;

    recovery::Handle* handle = nullptr;
    if (recovery::New(1, &handle) != SC_OK || handle == nullptr) return 2;

    constexpr std::uint64_t target = 0x8000000000000001ULL;
    constexpr std::uint64_t next_target = 0x8000000000000002ULL;
    constexpr std::uint64_t epoch = 0xfedcba9876543210ULL;
    constexpr std::uint64_t recovery_id = 0xffffffff00000001ULL;
    constexpr std::uint64_t source_frame_id = 0x89abcdefULL;

    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_FRAME, 0, 1, epoch, 0, 1),
               SC_MEDIA_RECEIVER_RESULT_IGNORED, 0, 0, 0, 0)) return 3;
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_MARKER, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_ARMED, target, epoch, recovery_id, source_frame_id)) {
        return 4;
    }
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_FRAME, 1, target, epoch, 0, source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_BOUND, target, epoch, recovery_id, source_frame_id)) {
        return 5;
    }
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_ACCEPTED, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_ACCEPTED_ACK, target, epoch, recovery_id, source_frame_id)) {
        return 6;
    }
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_ACCEPTED, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_IGNORED, 0, 0, 0, 0)) return 7;
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_OUTPUT, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_OUTPUT_ACK, target, epoch, recovery_id, source_frame_id)) {
        return 8;
    }
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_OUTPUT, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_IGNORED, 0, 0, 0, 0)) return 9;

    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_DECODER_RESET, 0, next_target, 0, 0, 0),
               SC_MEDIA_RECEIVER_RESULT_RESET, 0, 0, 0, 0)) return 10;
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_OUTPUT, 0, target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_IGNORED, 0, 0, 0, 0)) return 11;
    if (!Tuple(Apply(handle, SC_MEDIA_RECEIVER_EVENT_MARKER, 0, next_target, epoch, recovery_id,
                     source_frame_id),
               SC_MEDIA_RECEIVER_RESULT_IGNORED, 0, 0, 0, 0)) return 12;

    recovery::Handle* pending = nullptr;
    if (recovery::New(5, &pending) != SC_OK || pending == nullptr) return 13;
    constexpr std::uint64_t pending_epoch = 0x8000000000000011ULL;
    constexpr std::uint64_t pending_target = 0x8000000000000012ULL;
    if (!Tuple(Apply(pending, SC_MEDIA_RECEIVER_EVENT_MARKER, 0, pending_target, pending_epoch,
                     3, 10),
               SC_MEDIA_RECEIVER_RESULT_PENDING, pending_target, pending_epoch, 3, 10)) return 14;
    if (!Tuple(Apply(pending, SC_MEDIA_RECEIVER_EVENT_FRAME, 1, 5, pending_epoch, 0, 10),
               SC_MEDIA_RECEIVER_RESULT_BOUND, pending_target, pending_epoch, 3, 10)) return 15;

    recovery::Handle* mismatch = nullptr;
    if (recovery::New(5, &mismatch) != SC_OK || mismatch == nullptr) return 16;
    if (!Tuple(Apply(mismatch, SC_MEDIA_RECEIVER_EVENT_MARKER, 0, pending_target, pending_epoch,
                     3, 10),
               SC_MEDIA_RECEIVER_RESULT_PENDING, pending_target, pending_epoch, 3, 10)) return 17;
    if (!Tuple(Apply(mismatch, SC_MEDIA_RECEIVER_EVENT_FRAME, 1, 5, pending_epoch + 1, 0, 10),
               SC_MEDIA_RECEIVER_RESULT_REJECTED, 0, 0, 0, 0)) return 18;
    if (!Tuple(Apply(mismatch, SC_MEDIA_RECEIVER_EVENT_FRAME, 1, 5, pending_epoch, 0, 10),
               SC_MEDIA_RECEIVER_RESULT_REJECTED, 0, 0, 0, 0)) return 19;

    if (recovery::Free(mismatch) != SC_OK || recovery::Free(pending) != SC_OK ||
        recovery::Free(handle) != SC_OK) return 20;
    return 0;
}
