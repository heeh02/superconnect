#include "core/received_video_access_unit.hpp"

#include "superconnect_video_meta.h"

namespace superconnect {

std::optional<ReceivedVideoAccessUnitView> decode_received_video_access_unit(
    std::span<const std::uint8_t> payload,
    std::uint8_t frameFlags
) noexcept {
    if (payload.empty()) return std::nullopt;
    ScVideoMetaDecodeV1 decoded{};
    decoded.struct_size = sizeof(decoded);
    decoded.api_version = SC_API_VERSION_V1;
    if (sc_video_meta_decode_v1(payload.data(), payload.size(), &decoded) != SC_OK
        || decoded.result == SC_VIDEO_META_MALFORMED) {
        return std::nullopt;
    }
    if (decoded.result == SC_VIDEO_META_VALID) {
        const auto offset = static_cast<std::size_t>(decoded.payload_offset);
        if (offset >= payload.size()) return std::nullopt;
        return ReceivedVideoAccessUnitView{
            .payload = payload.subspan(offset),
            .keyframe = decoded.is_keyframe != 0,
            .metadataPresent = true,
            .sourceFrameId = decoded.source_frame_id,
            .streamEpoch = decoded.stream_epoch,
        };
    }
    return ReceivedVideoAccessUnitView{
        .payload = payload,
        .keyframe = (frameFlags & 0x01U) != 0,
    };
}

}  // namespace superconnect
