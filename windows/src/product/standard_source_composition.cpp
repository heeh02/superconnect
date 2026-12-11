#include "product/windows_product_composition.hpp"

#include "superconnect_capability.h"
#include "superconnect_collaboration_intent.h"

namespace {

constexpr superconnect::WindowsSourceProductComposition kSourceComposition{
    .apiVersion = 1,
    .authorizedCapabilities = SC_CAPABILITY_BIT_MEDIA_HOST
        | SC_CAPABILITY_BIT_PROJECTION_MIRROR
        | SC_CAPABILITY_BIT_TRANSPORT_TCP,
    .capabilityIntentProductProfile = {
        .local_role_bits = SC_COLLABORATION_INTENT_BIT_ROLE_SOURCE,
        .source_topology_bits = SC_COLLABORATION_INTENT_BIT_SOURCE_MIRROR,
        .sink_presentation_bits = SC_COLLABORATION_INTENT_BIT_SINK_WINDOWED,
        .input_policy_bits = SC_COLLABORATION_INTENT_BIT_INPUT_VIEW_ONLY,
        .transport_preference_bits = SC_COLLABORATION_INTENT_BIT_TRANSPORT_RELIABLE,
        .topology_bits = SC_COLLABORATION_INTENT_BIT_TOPOLOGY_DIRECT,
    },
};

}  // namespace

const superconnect::WindowsSourceProductComposition&
superconnect::windows_source_product_composition() noexcept {
    return kSourceComposition;
}
