#include "core/rust_capability.hpp"

#include <utility>

namespace superconnect {

RustCapabilityNegotiation::RustCapabilityNegotiation(
    std::uint64_t generation,
    std::uint64_t authorizedCapabilities,
    std::uint8_t side,
    std::uint8_t localRole,
    std::uint8_t desiredPeerRole,
    std::uint8_t projection
) {
    ScCapabilityConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.generation = generation;
    config.authorized_capabilities = authorizedCapabilities;
    config.side = side;
    config.local_role = localRole;
    config.desired_peer_role = desiredPeerRole;
    config.projection = projection;
    config.transport = SC_CAPABILITY_TRANSPORT_TCP;
    if (sc_capability_negotiation_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustCapabilityNegotiation::~RustCapabilityNegotiation() {
    close();
}

RustCapabilityNegotiation::RustCapabilityNegotiation(
    RustCapabilityNegotiation&& other
) noexcept : handle_(std::exchange(other.handle_, nullptr)) {}

RustCapabilityNegotiation& RustCapabilityNegotiation::operator=(
    RustCapabilityNegotiation&& other
) noexcept {
    if (this != &other) {
        close();
        handle_ = std::exchange(other.handle_, nullptr);
    }
    return *this;
}

bool RustCapabilityNegotiation::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustCapabilityNegotiation::apply(
    const RustCapabilityEvent& input,
    RustCapabilityEffectBatch& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScCapabilityEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.generation = input.generation;
    event.capabilities = input.capabilities;
    event.negotiation_version = input.negotiationVersion;
    event.event_type = input.type;
    event.has_negotiation_version = input.hasNegotiationVersion ? 1 : 0;
    event.offerer_role = input.offererRole;
    event.selector_role = input.selectorRole;
    event.projection = input.projection;
    event.transport = input.transport;
    const auto status = sc_capability_negotiation_apply_v1(
        handle_, &event, output.values.data(), output.values.size(), &output.count
    );
    if (status != SC_OK) output.count = 0;
    return status;
}

ScStatus RustCapabilityNegotiation::snapshot(ScCapabilitySnapshotV1& output) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_capability_negotiation_snapshot_v1(handle_, &output);
}

void RustCapabilityNegotiation::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_capability_negotiation_free_v1(handle_));
    handle_ = nullptr;
}

RustCapabilityIntentNegotiation::RustCapabilityIntentNegotiation(
    std::uint64_t generation,
    std::uint64_t productCapabilities,
    std::uint64_t peerCapabilities,
    std::uint8_t side,
    std::uint8_t desiredPeerRole,
    std::uint8_t localRole,
    std::uint8_t sourceTopology,
    std::uint8_t sinkPresentation,
    std::uint8_t inputPolicy,
    std::uint8_t transportPreference,
    std::uint8_t topology
) {
    ScCapabilityIntentConfigV2 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    config.generation = generation;
    config.product_capabilities = productCapabilities;
    config.peer_capabilities = peerCapabilities;
    config.side = side;
    config.desired_peer_role = desiredPeerRole;
    config.local_role = localRole;
    config.source_topology = sourceTopology;
    config.sink_presentation = sinkPresentation;
    config.input_policy = inputPolicy;
    config.transport_preference = transportPreference;
    config.topology = topology;
    if (sc_capability_intent_negotiation_new_v2(&config, &handle_) != SC_OK) {
        handle_ = nullptr;
    }
}

RustCapabilityIntentNegotiation::~RustCapabilityIntentNegotiation() {
    close();
}

RustCapabilityIntentNegotiation::RustCapabilityIntentNegotiation(
    RustCapabilityIntentNegotiation&& other
) noexcept : handle_(std::exchange(other.handle_, nullptr)) {}

RustCapabilityIntentNegotiation& RustCapabilityIntentNegotiation::operator=(
    RustCapabilityIntentNegotiation&& other
) noexcept {
    if (this != &other) {
        close();
        handle_ = std::exchange(other.handle_, nullptr);
    }
    return *this;
}

bool RustCapabilityIntentNegotiation::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustCapabilityIntentNegotiation::apply(
    const RustCapabilityIntentEvent& input,
    RustCapabilityIntentEffectBatch& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScCapabilityIntentEventV2 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    event.generation = input.generation;
    event.negotiation_version = input.negotiationVersion;
    event.event_type = input.type;
    event.has_negotiation_version = input.hasNegotiationVersion ? 1 : 0;
    event.offerer_role = input.offererRole;
    event.selector_role = input.selectorRole;
    event.projection = input.projection;
    event.transport = input.transport;
    event.local_role = input.localRole;
    event.source_topology = input.sourceTopology;
    event.sink_presentation = input.sinkPresentation;
    event.input_policy = input.inputPolicy;
    event.transport_preference = input.transportPreference;
    event.topology = input.topology;
    const auto status = sc_capability_intent_negotiation_apply_v2(
        handle_, &event, output.values.data(), output.values.size(), &output.count
    );
    if (status != SC_OK) output.count = 0;
    return status;
}

ScStatus RustCapabilityIntentNegotiation::snapshot(
    ScCapabilityIntentSnapshotV2& output
) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_CAPABILITY_INTENT_API_VERSION_V2;
    return sc_capability_intent_negotiation_snapshot_v2(handle_, &output);
}

void RustCapabilityIntentNegotiation::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_capability_intent_negotiation_free_v2(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" std::uint32_t sc_windows_capability_active_marker_v1(void) {
    return 1;
}

extern "C" SC_WINDOWS_CAPABILITY_EXPORT std::uint32_t
sc_windows_capability_intent_v2_active_marker_v2(void) {
    return SC_CAPABILITY_INTENT_API_VERSION_V2;
}

extern "C" SC_WINDOWS_CAPABILITY_EXPORT std::uint32_t
sc_windows_core_abi_active_marker_v1(void) {
    return sc_core_abi_version_v1();
}
