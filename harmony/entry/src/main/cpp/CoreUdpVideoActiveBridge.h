#pragma once

#include <cstddef>
#include <cstdint>

#include "superconnect_udp_video.h"

namespace superconnect::udp_video {

class ReassemblerOwner final {
public:
    ReassemblerOwner();
    ~ReassemblerOwner();

    ReassemblerOwner(const ReassemblerOwner&) = delete;
    ReassemblerOwner& operator=(const ReassemblerOwner&) = delete;

    bool IsOpen() const;
    void Close();
    ScStatus Reset();
    ScStatus PrepareEpoch(std::uint32_t epoch, bool hasFirstSequence,
                          std::uint32_t firstSequence);
    ScStatus ActivateEpoch(std::uint32_t* activated);
    ScStatus Ingest(const std::uint8_t* bytes, std::size_t length, std::uint32_t* kind);
    ScStatus NextFrame(ScUdpVideoBytesViewV1* output);
    ScStatus State(ScUdpVideoStateV1* output) const;

    static bool RuntimeAvailable();

private:
    ScUdpVideoReassemblerV1* handle_ = nullptr;
};

} // namespace superconnect::udp_video
