#include "core/frame_codec.hpp"

#include "superconnect_core.h"

#include <stdexcept>

namespace superconnect {
namespace {

class ResetDecoderOnFailure {
public:
    explicit ResetDecoderOnFailure(ScFrameDecoderV1* decoder) noexcept : decoder_(decoder) {}
    ~ResetDecoderOnFailure() noexcept { if (decoder_ != nullptr) (void)sc_frame_decoder_reset_v1(decoder_); }
    void release() noexcept { decoder_ = nullptr; }
private:
    ScFrameDecoderV1* decoder_;
};
[[noreturn]] void throw_decoder_failure(ScStatus status) {
    if (status == SC_FRAME_TOO_LARGE) throw std::length_error("frame payload exceeds 16 MiB");
    throw std::runtime_error("Rust frame decoder failed");
}

[[noreturn]] void reset_and_throw(ScFrameDecoderV1* decoder, ScStatus status) {
    (void)sc_frame_decoder_reset_v1(decoder);
    throw_decoder_failure(status);
}
}  // namespace

std::vector<std::uint8_t> encode_frame(
    std::uint8_t channel,
    std::uint8_t flags,
    std::span<const std::uint8_t> payload
) {
    if (payload.size() > kMaxFramePayload) throw std::length_error("frame payload exceeds 16 MiB");

    const ScFrameV1 frame{
        static_cast<std::uint32_t>(sizeof(ScFrameV1)), SC_API_VERSION_V1,
        channel, flags, 0, payload.data(), payload.size()};
    std::vector<std::uint8_t> output(kFrameHeaderSize + payload.size());
    std::size_t needed = 0;
    const ScStatus status = sc_frame_encode_v1(&frame, output.data(), output.size(), &needed);
    if (status == SC_FRAME_TOO_LARGE) throw std::length_error("frame payload exceeds 16 MiB");
    if (status != SC_OK || needed != output.size()) {
        throw std::runtime_error("Rust frame encoder failed");
    }
    return output;
}

FrameDecoder::FrameDecoder() {
    const ScFrameDecoderConfigV1 config{
        static_cast<std::uint32_t>(sizeof(ScFrameDecoderConfigV1)), SC_API_VERSION_V1, 0};
    ScFrameDecoderV1* decoder = nullptr;
    if (sc_core_abi_version_v1() != SC_API_VERSION_V1
        || sc_core_abi_identity_v1() != SC_CORE_CANONICAL_ABI_ID_V1
        || sc_frame_decoder_new_v1(&config, &decoder) != SC_OK || decoder == nullptr)
        throw std::runtime_error("Rust frame decoder initialization failed");
    decoder_ = decoder;
}

FrameDecoder::~FrameDecoder() { (void)sc_frame_decoder_free_v1(static_cast<ScFrameDecoderV1*>(decoder_)); }

std::vector<Frame> FrameDecoder::push(std::span<const std::uint8_t> bytes) {
    auto* decoder = static_cast<ScFrameDecoderV1*>(decoder_);
    ScStatus status = sc_frame_decoder_push_v1(decoder, bytes.data(), bytes.size());
    if (status != SC_OK) reset_and_throw(decoder, status);

    std::vector<Frame> frames;
    for (;;) {
        ScFrameViewV1 view{};
        view.struct_size = static_cast<std::uint32_t>(sizeof(view));
        view.api_version = SC_API_VERSION_V1;
        status = sc_frame_decoder_next_v1(decoder, &view);
        if (status == SC_NO_FRAME) return frames;
        if (status != SC_OK) reset_and_throw(decoder, status);

        ResetDecoderOnFailure resetOnFailure(decoder);
        Frame frame{view.channel, view.flags, {}};
        if (view.payload_length != 0) {
            if (view.payload == nullptr) throw_decoder_failure(SC_INTERNAL_ERROR);
            frame.payload.assign(view.payload, view.payload + view.payload_length);
        }
        frames.push_back(std::move(frame));
        status = sc_frame_decoder_consume_v1(decoder, view.generation);
        if (status != SC_OK) throw_decoder_failure(status);
        resetOnFailure.release();
    }
}

}  // namespace superconnect
