#include "core/receiver_session.hpp"

#ifdef SUPERCONNECT_HAS_RUST_CAPABILITY

#include <utility>
#include <vector>

namespace superconnect {
namespace {

std::optional<RustCapabilityEvent> decode_wire(std::string_view json) {
    ScCapabilityEventV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    if (sc_capability_wire_decode_v1(
            reinterpret_cast<const std::uint8_t*>(json.data()), json.size(), &value
        ) != SC_OK) return std::nullopt;
    return RustCapabilityEvent{
        .type = value.event_type, .generation = value.generation,
        .capabilities = value.capabilities,
        .negotiationVersion = value.negotiation_version,
        .hasNegotiationVersion = value.has_negotiation_version == 1,
        .offererRole = value.offerer_role, .selectorRole = value.selector_role,
        .projection = value.projection, .transport = value.transport,
    };
}

std::optional<std::string> encode_wire(const ScCapabilityEffectV1& effect) {
    if (effect.effect_type < SC_CAPABILITY_EFFECT_SEND_OFFER
        || effect.effect_type > SC_CAPABILITY_EFFECT_SEND_COMMIT) return std::nullopt;
    ScCapabilityEventV1 value{};
    value.struct_size = sizeof(value);
    value.api_version = SC_API_VERSION_V1;
    value.generation = effect.generation;
    value.capabilities = effect.capabilities;
    value.negotiation_version = effect.negotiation_version;
    value.event_type = static_cast<std::uint8_t>(effect.effect_type + 1);
    value.has_negotiation_version = 1;
    value.offerer_role = effect.offerer_role;
    value.selector_role = effect.selector_role;
    value.projection = effect.projection;
    value.transport = effect.transport;
    std::size_t needed = 0;
    if (sc_capability_wire_encode_v1(&value, nullptr, 0, &needed) != SC_BUFFER_TOO_SMALL
        || needed == 0 || needed > 1024) return std::nullopt;
    std::vector<std::uint8_t> bytes(needed);
    std::size_t written = needed;
    if (sc_capability_wire_encode_v1(&value, bytes.data(), bytes.size(), &written) != SC_OK
        || written != bytes.size()) return std::nullopt;
    return std::string(reinterpret_cast<const char*>(bytes.data()), bytes.size());
}

std::optional<ReceiverCapabilityBinding> binding(const ScCapabilityEffectV1& effect) {
    if (effect.local_role != SC_CAPABILITY_ROLE_RECEIVER
        || effect.peer_role != SC_CAPABILITY_ROLE_HOST
        || effect.transport != SC_CAPABILITY_TRANSPORT_TCP
        || (effect.negotiated != 0 && effect.negotiated != 1)) {
        return std::nullopt;
    }
    CapabilityProjection projection = CapabilityProjection::extend;
    switch (effect.projection) {
    case SC_CAPABILITY_PROJECTION_EXTEND:
        projection = CapabilityProjection::extend;
        break;
    case SC_CAPABILITY_PROJECTION_MIRROR:
        projection = CapabilityProjection::mirror;
        break;
    case SC_CAPABILITY_PROJECTION_PRIMARY:
        projection = CapabilityProjection::primary;
        break;
    default:
        return std::nullopt;
    }
    return ReceiverCapabilityBinding{
        .localRole = CapabilityMediaRole::receiver,
        .peerRole = CapabilityMediaRole::host,
        .projection = projection,
        .negotiated = effect.negotiated == 1,
    };
}

}  // namespace

bool ReceiverSession::begin_capability(
    std::optional<std::uint16_t> version,
    std::optional<std::uint16_t> intentVersion,
    std::uint32_t projectionValue
) {
    CapabilityProjection legacyProjection = CapabilityProjection::extend;
    if (intentVersion != 2) {
        if (projectionValue == SC_SESSION_HELLO_PROJECTION_MIRROR_V1) {
            legacyProjection = CapabilityProjection::mirror;
        } else if (projectionValue == SC_SESSION_HELLO_PROJECTION_PRIMARY_V1) {
            legacyProjection = CapabilityProjection::primary;
        } else if (projectionValue != 0
                   && projectionValue != SC_SESSION_HELLO_PROJECTION_EXTEND_V1) {
            fail_capability("invalid projectionMode");
            return false;
        }
    }
    if (capabilityHelloObserved_) {
        if (peerCapabilityVersion_ != version
            || peerCapabilityIntentVersion_ != intentVersion
            || legacyRequestedProjection_ != legacyProjection) {
            fail_capability("duplicate hello changed capability intent");
            return false;
        }
        return true;
    }
    capabilityHelloObserved_ = true;
    peerCapabilityVersion_ = version;
    peerCapabilityIntentVersion_ = intentVersion;
    legacyRequestedProjection_ = legacyProjection;
    return true;
}

void ReceiverSession::handle_capability(std::string_view json) {
    if (!capabilityHelloObserved_) {
        if (callbacks_.onLog) callbacks_.onLog("ignored capability before hello");
        return;
    }
    if (peerCapabilityIntentVersion_ == 2) {
        fail_capability("legacy capability entered capability intent v2");
        return;
    }
    const auto event = decode_wire(json);
    if (!event) {
        fail_capability("malformed capability envelope");
        return;
    }
    if (capabilityCore_) {
        apply_capability(*event);
        return;
    }
    if (capabilityOperation_ == 0) {
        if (pendingCapabilityEvent_) {
            fail_capability("multiple capability messages arrived before session commit");
        } else {
            pendingCapabilityEvent_ = *event;
        }
        return;
    }
    start_typed_capability(*event);
}

void ReceiverSession::apply_capability(const RustCapabilityEvent& event) {
    if (!capabilityCore_ || capabilityFailed_) return;
    RustCapabilityEffectBatch effects;
    if (capabilityCore_->apply(event, effects) != SC_OK) {
        fail_capability("capability reducer rejected wire values");
        return;
    }
    execute_capability_effects(effects);
}

void ReceiverSession::execute_capability_effects(const RustCapabilityEffectBatch& effects) {
    for (std::size_t index = 0; index < effects.count; ++index) {
        const auto& effect = effects.values[index];
        if (effect.effect_type >= SC_CAPABILITY_EFFECT_SEND_OFFER
            && effect.effect_type <= SC_CAPABILITY_EFFECT_SEND_COMMIT) {
            const auto message = encode_wire(effect);
            if (!message || !send_control(*message)) {
                fail_capability("capability send failed");
                return;
            }
            continue;
        }
        switch (effect.effect_type) {
        case SC_CAPABILITY_EFFECT_COMMITTED:
            if (callbacks_.onLog) callbacks_.onLog("Rust capability binding committed");
            break;
        case SC_CAPABILITY_EFFECT_CONNECTED: {
            const auto connected = binding(effect);
            if (!connected
                || connected->projection != desiredProjection_) {
                fail_capability("capability binding does not match requested intent");
                return;
            }
            capabilityBinding_ = *connected;
            finish_capability_commit();
            break;
        }
        case SC_CAPABILITY_EFFECT_REJECTED:
            if (callbacks_.onLog) {
                callbacks_.onLog("Rust capability event rejected: "
                                 + std::to_string(effect.reason));
            }
            break;
        case SC_CAPABILITY_EFFECT_FATAL:
            fail_capability("capability negotiation failed: "
                            + std::to_string(effect.reason));
            return;
        default:
            fail_capability("capability reducer emitted unknown effect");
            return;
        }
    }
}

void ReceiverSession::start_typed_capability(const RustCapabilityEvent& offer) {
    if (capabilityCore_ || peerCapabilityVersion_ != 1
        || offer.type != SC_CAPABILITY_EVENT_OFFER || offer.generation == 0) {
        fail_capability("typed capability transaction did not begin with an offer");
        return;
    }
    desiredProjection_ = static_cast<CapabilityProjection>(offer.projection);
    capabilityCore_ = std::make_unique<RustCapabilityNegotiation>(
        offer.generation, authorizedCapabilities_, SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER, SC_CAPABILITY_ROLE_HOST, offer.projection
    );
    if (!capabilityCore_->available()) {
        fail_capability("edition does not authorize requested capability");
        return;
    }
    apply_capability({
        .type = SC_CAPABILITY_EVENT_PEER_HELLO,
        .generation = offer.generation,
        .negotiationVersion = 1,
        .hasNegotiationVersion = true,
    });
    if (!capabilityFailed_) apply_capability(offer);
}

void ReceiverSession::begin_capability_commit(std::uint64_t operation) {
    if (operation == 0 || capabilityOperation_ != 0 || !capabilityHelloObserved_) {
        fail_capability("invalid capability commit operation");
        return;
    }
    capabilityOperation_ = operation;
    if (peerCapabilityIntentVersion_ == 2) {
        begin_capability_intent_v2_if_ready();
        return;
    }
    if (peerCapabilityVersion_ == 1) {
        if (pendingCapabilityEvent_) {
            const auto pending = *pendingCapabilityEvent_;
            pendingCapabilityEvent_.reset();
            start_typed_capability(pending);
        }
        return;
    }
    if (legacyRequestedProjection_ != CapabilityProjection::extend) {
        fail_capability("legacy peer cannot negotiate mirror or primary");
        return;
    }
    desiredProjection_ = CapabilityProjection::extend;
    capabilityCore_ = std::make_unique<RustCapabilityNegotiation>(
        generation_, authorizedCapabilities_, SC_CAPABILITY_SIDE_SELECTOR,
        SC_CAPABILITY_ROLE_RECEIVER, SC_CAPABILITY_ROLE_HOST,
        SC_CAPABILITY_PROJECTION_EXTEND
    );
    if (!capabilityCore_->available()) {
        fail_capability("edition does not authorize legacy extend");
        return;
    }
    apply_capability({
        .type = SC_CAPABILITY_EVENT_PEER_HELLO,
        .generation = generation_,
        .negotiationVersion = peerCapabilityVersion_.value_or(0),
        .hasNegotiationVersion = peerCapabilityVersion_.has_value(),
    });
}

void ReceiverSession::finish_capability_commit() {
    if (capabilityOperation_ == 0) return;
    if (!capabilityFailed_ && !capabilityBinding_) return;
    bool success = false;
    if (!capabilityFailed_ && capabilityBinding_ && !capabilityBindingApplied_) {
        capabilityBindingApplied_ = true;
        success = callbacks_.onCapabilityBinding
            && callbacks_.onCapabilityBinding(*capabilityBinding_);
    }
    const auto operation = capabilityOperation_;
    capabilityOperation_ = 0;
    apply_event(SC_SESSION_EVENT_CAPABILITIES_COMMITTED,
                operation, 0, 0, 0, success);
}

void ReceiverSession::fail_capability(std::string reason) {
    if (capabilityFailed_) return;
    capabilityFailed_ = true;
    if (callbacks_.onLog) callbacks_.onLog(std::move(reason));
    if (capabilityOperation_ != 0) {
        finish_capability_commit();
    } else {
        fail_transport("capability_failed", SC_CONTROL_ERROR_REASON_CAPABILITY_FAILED_V1);
    }
}

}  // namespace superconnect

#endif
