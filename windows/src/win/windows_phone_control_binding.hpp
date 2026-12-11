#pragma once

#include "core/receiver_session.hpp"
#include "superconnect_collaboration_intent.h"

namespace superconnect {

inline bool windows_legacy_input_binding(const ReceiverCapabilityBinding& binding) noexcept {
    return binding.negotiated && binding.projection != CapabilityProjection::mirror
        && binding.inputPolicy == capability_intent_v2_wire::CapabilityIntentV2InputPolicy::remote_control;
}

// The authenticated source advertises this exact profile only while its per-session
// consent and native injection service are live. Broad support masks are not consent.
inline bool windows_phone_control_binding(const ReceiverCapabilityBinding& binding) noexcept {
    using namespace capability_intent_v2_wire;
    const capability_intent_profile_v2_wire::CapabilityIntentProfileV2Axes expected{
        SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        SC_COLLABORATION_INTENT_BIT_INPUT_REMOTE_CONTROL,
        SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT};
    return binding.negotiated && binding.intentV2
        && binding.localRole == CapabilityMediaRole::receiver && binding.peerRole == CapabilityMediaRole::host
        && binding.projection == CapabilityProjection::mirror
        && binding.sinkPresentation == CapabilityIntentV2SinkPresentation::windowed
        && binding.inputPolicy == CapabilityIntentV2InputPolicy::remote_control
        && binding.transportPreference == CapabilityIntentV2TransportPreference::reliable
        && binding.topology == CapabilityIntentV2Topology::direct && binding.peerProfile == expected;
}

struct WindowsPeerControlSnapshot {
    std::uint64_t generation = 0;
    bool ready = false;
    bool recordActive = false;
    std::optional<ReceiverCapabilityBinding> binding;
    [[nodiscard]] bool phone_authorized() const noexcept {
        return generation != 0 && ready && recordActive && binding
            && windows_phone_control_binding(*binding);
    }
};

}  // namespace superconnect
