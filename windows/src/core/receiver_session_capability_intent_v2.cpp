#include "core/receiver_session.hpp"

#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY

#include <string>

namespace superconnect {

void ReceiverSession::handle_capability_intent_profile_v2(std::string_view json) {
    using namespace capability_intent_profile_v2_wire;
    if (!capabilityHelloObserved_ || peerCapabilityIntentVersion_ != 2) {
        fail_capability("capability intent profile entered legacy negotiation");
        return;
    }
    if (capabilityIntentProfileObserved_) {
        fail_capability("duplicate capability intent profile");
        return;
    }
    const auto decoded = decode_capability_intent_profile_v2(json);
    if (!decoded.ok() || decoded.value->sender_role != CapabilityIntentProfileV2Role::source) {
        fail_capability("malformed or role-mismatched capability intent profile");
        return;
    }
    capabilityIntentProfileObserved_ = true;
    peerCapabilityIntentProfile_ = *decoded.value;
    begin_capability_intent_v2_if_ready();
}

void ReceiverSession::handle_capability_intent_v2(std::string_view json) {
    using namespace capability_intent_v2_wire;
    if (!capabilityHelloObserved_ || peerCapabilityIntentVersion_ != 2) {
        fail_capability("capability intent transaction entered legacy negotiation");
        return;
    }
    const auto decoded = decode_capability_intent_v2_wire(json);
    if (!decoded.ok()) {
        fail_capability("malformed capability intent transaction");
        return;
    }
    const auto& message = decoded.value;
    if (!peerCapabilityIntentProfile_) {
        fail_capability("capability intent transaction preceded peer profile");
        return;
    }
    if (message.generation != peerCapabilityIntentProfile_->generation) {
        if (callbacks_.onLog) {
            callbacks_.onLog(
                "stale capability intent generation fenced: "
                + std::to_string(message.generation)
            );
        }
        return;
    }
    switch (message.kind) {
    case CapabilityIntentV2WireKind::offer:
        if (capabilityIntentOfferObserved_) {
            fail_capability("duplicate capability intent offer");
            return;
        }
        capabilityIntentOfferObserved_ = true;
        if (capabilityOperation_ == 0 || !capabilityIntentProductProfileSent_) {
            pendingCapabilityIntentOffer_ = message;
            return;
        }
        start_capability_intent_v2(message);
        return;
    case CapabilityIntentV2WireKind::commit:
        if (!capabilityIntentCore_ || !acceptedCapabilityIntentOffer_) {
            fail_capability("capability intent commit preceded offer");
            return;
        }
        if (capabilityIntentCommitObserved_) {
            fail_capability("duplicate capability intent commit");
            return;
        }
        capabilityIntentCommitObserved_ = true;
        apply_capability_intent_v2(message);
        return;
    case CapabilityIntentV2WireKind::selection:
        fail_capability("selector received capability intent selection");
        return;
    }
    fail_capability("unknown capability intent transaction kind");
}

void ReceiverSession::begin_capability_intent_v2_if_ready() {
    using namespace capability_intent_profile_v2_wire;
    if (capabilityFailed_ || capabilityOperation_ == 0
        || peerCapabilityIntentVersion_ != 2 || !peerCapabilityIntentProfile_
        || capabilityIntentProductProfileSent_) {
        return;
    }
    const auto product = ProductCapabilityProfileV2::from_axes(
        capabilityIntentProductProfile_
    );
    if (!product
        || (capabilityIntentProductProfile_.local_role_bits
            & SC_COLLABORATION_INTENT_BIT_ROLE_SINK) == 0) {
        fail_capability("product composition supplied an invalid capability intent profile");
        return;
    }
    const auto encoded = encode_capability_intent_profile_v2({
        .generation = peerCapabilityIntentProfile_->generation,
        .schema_version = 2,
        .sender_role = CapabilityIntentProfileV2Role::sink,
        .product_profile = *product,
    });
    if (!encoded.ok() || !send_control(encoded.json)) {
        fail_capability("capability intent product profile send failed");
        return;
    }
    capabilityIntentProductProfileSent_ = true;
    if (pendingCapabilityIntentOffer_) {
        const auto offer = *pendingCapabilityIntentOffer_;
        pendingCapabilityIntentOffer_.reset();
        start_capability_intent_v2(offer);
    }
}

void ReceiverSession::start_capability_intent_v2(
    const capability_intent_v2_wire::CapabilityIntentV2WireMessage& offer
) {
    using namespace capability_intent_v2_wire;
    if (capabilityIntentCore_ || !peerCapabilityIntentProfile_
        || offer.kind != CapabilityIntentV2WireKind::offer
        || offer.generation != peerCapabilityIntentProfile_->generation
        || offer.offerer_role != CapabilityIntentV2Role::source
        || offer.selector_role != CapabilityIntentV2Role::sink) {
        fail_capability("capability intent transaction did not begin with a source offer");
        return;
    }
    capabilityIntentCore_ = std::make_unique<RustCapabilityIntentNegotiation>(
        offer.generation,
        capabilityIntentProductProfile_.capability_bits(),
        peerCapabilityIntentProfile_->peer_profile.capability_bits(),
        SC_CAPABILITY_INTENT_SIDE_SELECTOR,
        SC_COLLABORATION_INTENT_ROLE_SOURCE,
        SC_COLLABORATION_INTENT_ROLE_SINK,
        static_cast<std::uint8_t>(offer.source_topology),
        static_cast<std::uint8_t>(offer.sink_presentation),
        static_cast<std::uint8_t>(offer.input_policy),
        static_cast<std::uint8_t>(offer.transport_preference),
        static_cast<std::uint8_t>(offer.topology)
    );
    if (!capabilityIntentCore_->available()) {
        fail_capability("product profile does not authorize requested capability intent");
        return;
    }
    acceptedCapabilityIntentOffer_ = offer;
    RustCapabilityIntentEffectBatch effects;
    const RustCapabilityIntentEvent hello{
        .type = SC_CAPABILITY_INTENT_EVENT_PEER_HELLO,
        .generation = offer.generation,
        .negotiationVersion = 2,
        .hasNegotiationVersion = true,
    };
    if (capabilityIntentCore_->apply(hello, effects) != SC_OK) {
        fail_capability("capability intent reducer rejected peer hello");
        return;
    }
    execute_capability_intent_v2_effects(effects);
    if (!capabilityFailed_) apply_capability_intent_v2(offer);
}

void ReceiverSession::apply_capability_intent_v2(
    const capability_intent_v2_wire::CapabilityIntentV2WireMessage& message
) {
    using namespace capability_intent_v2_wire;
    if (!capabilityIntentCore_ || capabilityFailed_) return;
    std::uint8_t type = 0;
    switch (message.kind) {
    case CapabilityIntentV2WireKind::offer:
        type = SC_CAPABILITY_INTENT_EVENT_OFFER;
        break;
    case CapabilityIntentV2WireKind::selection:
        type = SC_CAPABILITY_INTENT_EVENT_SELECTION;
        break;
    case CapabilityIntentV2WireKind::commit:
        type = SC_CAPABILITY_INTENT_EVENT_COMMIT;
        break;
    }
    RustCapabilityIntentEffectBatch effects;
    const RustCapabilityIntentEvent event{
        .type = type,
        .generation = message.generation,
        .negotiationVersion = message.negotiation_version,
        .hasNegotiationVersion = true,
        .offererRole = static_cast<std::uint8_t>(message.offerer_role),
        .selectorRole = static_cast<std::uint8_t>(message.selector_role),
        .projection = static_cast<std::uint8_t>(message.projection),
        .transport = static_cast<std::uint8_t>(message.transport),
        .localRole = static_cast<std::uint8_t>(message.local_role),
        .sourceTopology = static_cast<std::uint8_t>(message.source_topology),
        .sinkPresentation = static_cast<std::uint8_t>(message.sink_presentation),
        .inputPolicy = static_cast<std::uint8_t>(message.input_policy),
        .transportPreference = static_cast<std::uint8_t>(message.transport_preference),
        .topology = static_cast<std::uint8_t>(message.topology),
    };
    if (capabilityIntentCore_->apply(event, effects) != SC_OK) {
        fail_capability("capability intent reducer rejected wire values");
        return;
    }
    execute_capability_intent_v2_effects(effects);
}

void ReceiverSession::execute_capability_intent_v2_effects(
    const RustCapabilityIntentEffectBatch& effects
) {
    using namespace capability_intent_v2_wire;
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        if (effect.effect_type == SC_CAPABILITY_INTENT_EFFECT_SEND_SELECTION) {
            const CapabilityIntentV2WireMessage selection{
                .kind = CapabilityIntentV2WireKind::selection,
                .generation = effect.generation,
                .negotiation_version = effect.negotiation_version,
                .offerer_role = static_cast<CapabilityIntentV2Role>(effect.offerer_role),
                .selector_role = static_cast<CapabilityIntentV2Role>(effect.selector_role),
                .projection = static_cast<CapabilityIntentV2SourceTopology>(effect.projection),
                .transport = static_cast<CapabilityIntentV2TransportPreference>(effect.transport),
                .local_role = static_cast<CapabilityIntentV2Role>(effect.resolved_local_role),
                .source_topology = static_cast<CapabilityIntentV2SourceTopology>(
                    effect.resolved_source_topology
                ),
                .sink_presentation = static_cast<CapabilityIntentV2SinkPresentation>(
                    effect.resolved_sink_presentation
                ),
                .input_policy = static_cast<CapabilityIntentV2InputPolicy>(
                    effect.resolved_input_policy
                ),
                .transport_preference = static_cast<CapabilityIntentV2TransportPreference>(
                    effect.resolved_transport_preference
                ),
                .topology = static_cast<CapabilityIntentV2Topology>(effect.resolved_topology),
            };
            const auto encoded = encode_capability_intent_v2_wire(selection);
            if (!encoded.ok() || !send_control(encoded.json)) {
                fail_capability("capability intent selection send failed");
                return;
            }
            continue;
        }
        switch (effect.effect_type) {
        case SC_CAPABILITY_INTENT_EFFECT_COMMITTED:
            if (callbacks_.onLog) {
                callbacks_.onLog("Rust capability intent binding committed");
            }
            break;
        case SC_CAPABILITY_INTENT_EFFECT_CONNECTED: {
            const auto& expected = acceptedCapabilityIntentOffer_;
            const bool valid = expected
                && effect.local_role == SC_COLLABORATION_INTENT_ROLE_SINK
                && effect.peer_role == SC_COLLABORATION_INTENT_ROLE_SOURCE
                && effect.negotiated == 1
                && effect.resolved_local_role == SC_COLLABORATION_INTENT_ROLE_SINK
                && effect.resolved_source_topology
                    == static_cast<std::uint8_t>(expected->source_topology)
                && effect.resolved_sink_presentation
                    == static_cast<std::uint8_t>(expected->sink_presentation)
                && effect.resolved_input_policy
                    == static_cast<std::uint8_t>(expected->input_policy)
                && effect.resolved_transport_preference
                    == static_cast<std::uint8_t>(expected->transport_preference)
                && effect.resolved_topology
                    == static_cast<std::uint8_t>(expected->topology)
                && effect.projection == effect.resolved_source_topology
                && effect.transport == effect.resolved_transport_preference;
            if (!valid) {
                fail_capability("capability intent binding does not match selected six axes");
                return;
            }
            capabilityBinding_ = ReceiverCapabilityBinding{
                .localRole = CapabilityMediaRole::receiver,
                .peerRole = CapabilityMediaRole::host,
                .projection = static_cast<CapabilityProjection>(effect.resolved_source_topology),
                .negotiated = true,
                .intentV2 = true,
                .sinkPresentation = static_cast<CapabilityIntentV2SinkPresentation>(
                    effect.resolved_sink_presentation
                ),
                .inputPolicy = static_cast<CapabilityIntentV2InputPolicy>(
                    effect.resolved_input_policy
                ),
                .transportPreference = static_cast<CapabilityIntentV2TransportPreference>(
                    effect.resolved_transport_preference
                ),
                .topology = static_cast<CapabilityIntentV2Topology>(effect.resolved_topology),
                .peerProfile = peerCapabilityIntentProfile_->peer_profile.axes(),
            };
            finish_capability_commit();
            break;
        }
        case SC_CAPABILITY_INTENT_EFFECT_REJECTED:
            if (effect.reason == SC_CAPABILITY_INTENT_REASON_STALE_GENERATION) {
                if (callbacks_.onLog) {
                    callbacks_.onLog("Rust fenced stale capability intent generation");
                }
                break;
            }
            fail_capability("capability intent event rejected out of order");
            return;
        case SC_CAPABILITY_INTENT_EFFECT_FATAL:
            fail_capability(
                "capability intent negotiation failed: " + std::to_string(effect.reason)
            );
            return;
        case SC_CAPABILITY_INTENT_EFFECT_SEND_OFFER:
        case SC_CAPABILITY_INTENT_EFFECT_SEND_COMMIT:
            fail_capability("selector reducer emitted an invalid capability intent message");
            return;
        default:
            fail_capability("capability intent reducer emitted unknown effect");
            return;
        }
    }
}

}  // namespace superconnect

#endif
