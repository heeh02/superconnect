#pragma once

#include "superconnect_receiver_presentation.h"

#include <cstdint>

#if defined(__GNUC__) || defined(__clang__)
#define SC_HARMONY_RECEIVER_PRESENTATION_EXPORT __attribute__((visibility("default")))
#else
#define SC_HARMONY_RECEIVER_PRESENTATION_EXPORT
#endif

extern "C" SC_HARMONY_RECEIVER_PRESENTATION_EXPORT std::uint32_t
sc_harmony_receiver_presentation_active_marker_v1(void);

namespace superconnect::receiver_presentation {

class ReceiverPresentationOwner final {
public:
    explicit ReceiverPresentationOwner(const ScReceiverPresentationConfigV1& config);
    ReceiverPresentationOwner(const ReceiverPresentationOwner&) = delete;
    ReceiverPresentationOwner& operator=(const ReceiverPresentationOwner&) = delete;
    ~ReceiverPresentationOwner();

    bool IsOpen() const;
    ScStatus Apply(const ScReceiverPresentationEventV1& event,
                   ScReceiverPresentationUpdateV1* update);
    ScReceiverPresentationSnapshotV1 Snapshot() const;
    ScStatus Close();

private:
    ScReceiverPresentationV1* handle_ = nullptr;
};

}  // namespace superconnect::receiver_presentation

#undef SC_HARMONY_RECEIVER_PRESENTATION_EXPORT
