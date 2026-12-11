#include "core/source_session.hpp"
#include "core/frame_codec.hpp"

#include "superconnect_media_recovery.h"
#include "superconnect_video_meta.h"

#include <algorithm>
#include <limits>
#include <utility>

namespace superconnect {
namespace {

template<typename Value, typename Encoder>
std::optional<std::string> encode_value(Value value, Encoder encoder, std::size_t maximum) {
    std::size_t needed = 0;
    if (encoder(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > maximum) return std::nullopt;
    std::vector<std::uint8_t> bytes(needed);
    const auto capacity = needed;
    if (encoder(&value, bytes.data(), bytes.size(), &needed) != SC_OK
        || needed != capacity) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(bytes.data()), bytes.size());
}

ScSessionEventV1 event_base(std::uint32_t type, std::uint64_t generation) noexcept {
    ScSessionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.generation = generation;
    event.presence = SC_SESSION_FIELD_GENERATION;
    return event;
}

}  // namespace

void SourceSession::send_video_config() {
    if (videoConfigWritePending_ || videoConfigReady_) return;
    ScVideoConfigWireV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.codec = SC_VIDEO_CODEC_H264_V1;
    value.hdr = SC_VIDEO_HDR_OFF_V1;
    value.width = videoConfig_.width;
    value.height = videoConfig_.height;
    value.refresh_rate = videoConfig_.refreshRate;
    value.low_latency = 1;
    const auto encoded = encode_value(value, sc_video_config_wire_encode_v1, 256);
    if (!encoded) {
        fail("source video_config encoding failed");
        return;
    }
    videoConfigWritePending_ = true;
    const auto generation = generation_;
    const bool sent = send_control(
        std::span(reinterpret_cast<const std::uint8_t*>(encoded->data()), encoded->size()),
        [this, generation](bool success) {
            if (terminal_ || generation_ != generation || !videoConfigWritePending_) return;
            videoConfigWritePending_ = false;
            if (!success) {
                fail("source video_config write failed");
                return;
            }
            videoConfigReady_ = true;
            if (callbacks_.onReady) callbacks_.onReady();
        });
    if (!sent) videoConfigWritePending_ = false;
}

bool SourceSession::can_accept_video() const noexcept {
    const bool stateAllowsVideo = state_ == SourceSessionState::ready
        || state_ == SourceSessionState::streaming;
    return !terminal_ && connection_ && mediaLedger_ && ready_ && videoConfigReady_
        && stateAllowsVideo && !pendingVideoWrite_;
}

bool SourceSession::send_video(
    std::span<const std::uint8_t> annexB,
    std::uint64_t sourceFrameId,
    std::uint32_t captureTimeMs,
    bool keyframe
) {
    const bool stateAllowsVideo = state_ == SourceSessionState::ready
        || state_ == SourceSessionState::streaming;
    const bool validStartCode = annexB.size() >= 3
        && annexB[0] == 0 && annexB[1] == 0
        && (annexB[2] == 1 || (annexB.size() >= 4
                               && annexB[2] == 0 && annexB[3] == 1));
    if (terminal_ || !connection_ || !mediaLedger_ || !ready_ || !videoConfigReady_
        || !stateAllowsVideo || pendingVideoWrite_ || sourceFrameId == 0
        || sourceFrameId > std::numeric_limits<std::uint32_t>::max() || !validStartCode) {
        return false;
    }
    ScVideoMetaV1 metadata{};
    metadata.struct_size = sizeof(metadata);
    metadata.api_version = SC_API_VERSION_V1;
    metadata.wire_version = 2;
    metadata.is_keyframe = keyframe ? 1 : 0;
    metadata.source_frame_id = static_cast<std::uint32_t>(sourceFrameId);
    metadata.capture_time_ms = captureTimeMs;
    metadata.access_unit_seq = static_cast<std::uint32_t>(sourceFrameId);
    metadata.stream_epoch = videoConfig_.streamEpoch;
    std::size_t metadataBytes = 0;
    if (sc_video_meta_encode_v1(&metadata, nullptr, 0, &metadataBytes) != SC_BUFFER_TOO_SMALL
        || metadataBytes == 0) return false;
    std::vector<std::uint8_t> media(metadataBytes + annexB.size());
    if (sc_video_meta_encode_v1(&metadata, media.data(), metadataBytes, &metadataBytes) != SC_OK) {
        return false;
    }
    std::copy(annexB.begin(), annexB.end(), media.begin() + metadataBytes);
    std::vector<std::uint8_t> frame;
    if (connection_->seal_frame(
            static_cast<std::uint8_t>(Channel::video), keyframe ? 1U : 0U, media, frame) != SC_OK) {
        return false;
    }
    std::uint64_t token = 0;
    bool accepted = false;
    if (mediaLedger_->record_encoded(
            generation_, sourceFrameId, frame.size(), captureTimeMs, token, accepted) != SC_OK
        || !accepted || token == 0) return false;
    if (nextWriteOperation_ == 0) {
        static_cast<void>(mediaLedger_->record_terminal(
            generation_, token, SC_MEDIA_LEDGER_TERMINAL_DROPPED,
            SC_MEDIA_LEDGER_DROP_IDENTIFIER_EXHAUSTED));
        fail("source writer identity exhausted");
        return false;
    }
    const WriteIdentity identity{generation_, nextWriteOperation_++};
    pendingVideoWrite_ = identity;
    pendingVideoToken_ = token;
    const bool acceptedByWriter = callbacks_.write(
        std::move(frame),
        [this, identity, token](bool success) {
            if (terminal_ || generation_ != identity.generation
                || !pendingVideoWrite_ || *pendingVideoWrite_ != identity
                || !mediaLedger_) return;
            pendingVideoWrite_.reset();
            pendingVideoToken_ = 0;
            const auto status = mediaLedger_->record_terminal(
                identity.generation, token,
                success ? SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED
                        : SC_MEDIA_LEDGER_TERMINAL_DROPPED,
                success ? 0 : SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE);
            if (status != SC_OK) {
                fail("source media completion ledger rejected");
                return;
            }
            if (!success) {
                fail("source video write failed");
                return;
            }
            if (!streaming_) {
                RustSecureConnectionEffectBatch effects;
                if (connection_->apply_raw(
                        event_base(SC_SESSION_EVENT_STREAMING_STARTED, generation_),
                        effects) != SC_OK) {
                    fail("source streaming transition rejected");
                    return;
                }
                execute(effects);
            }
        });
    if (!acceptedByWriter) {
        pendingVideoWrite_.reset();
        pendingVideoToken_ = 0;
        static_cast<void>(mediaLedger_->record_terminal(
            generation_, token, SC_MEDIA_LEDGER_TERMINAL_DROPPED,
            SC_MEDIA_LEDGER_DROP_ROUTE_UNAVAILABLE));
        fail("source video writer rejected frame");
        return false;
    }
    return true;
}

}  // namespace superconnect
