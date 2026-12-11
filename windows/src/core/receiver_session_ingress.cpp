#include "core/receiver_session.hpp"

namespace superconnect {

void ReceiverSession::ingest(std::span<const std::uint8_t> input) {
    if (state() == ReceiverSessionState::closed || state() == ReceiverSessionState::failed) return;
#ifdef SUPERCONNECT_HAS_RUST_SECURE_CONNECTION
    if (!sessionCore_ || !sessionCore_->available()) {
        fail_transport("secure ingress runtime unavailable");
        return;
    }
    static_cast<void>(run_receiver_staged_ingress(
        *sessionCore_, input,
        [this](const RustSecureInboundFrame& frame) { return route_staged_frame(frame); },
        [this](ReceiverStagedIngressStop reason, ScStatus status) {
            stop_staged_ingress(reason, status);
        }
    ));
#else
    static_cast<void>(input);
    fail_transport("secure ingress runtime unavailable");
#endif
}

#ifdef SUPERCONNECT_HAS_RUST_SECURE_CONNECTION
ReceiverStagedRouteResult ReceiverSession::route_staged_frame(
    const RustSecureInboundFrame& frame
) {
    if (frame.inboundGeneration == 0 || frame.inboundGeneration <= lastInboundGeneration_) {
        return ReceiverStagedRouteResult::staleGeneration;
    }
    lastInboundGeneration_ = frame.inboundGeneration;
    const bool invalidControl = frame.channel == static_cast<std::uint8_t>(Channel::control)
        && !frame.control;
    handle_frame(frame);
    if (state() == ReceiverSessionState::closed) return ReceiverStagedRouteResult::terminal;
    if (state() == ReceiverSessionState::failed) {
        return invalidControl ? ReceiverStagedRouteResult::routeFailure
                              : ReceiverStagedRouteResult::effectFailure;
    }
    return ReceiverStagedRouteResult::completed;
}

void ReceiverSession::stop_staged_ingress(
    ReceiverStagedIngressStop reason,
    ScStatus
) {
    if (reason == ReceiverStagedIngressStop::terminal
        || state() == ReceiverSessionState::closed
        || state() == ReceiverSessionState::failed) return;
    if (reason == ReceiverStagedIngressStop::runtimeFailure && sessionCore_) {
        RustSecureConnectionEffectBatch terminal;
        if (sessionCore_->drain_pending(terminal) == SC_OK) {
            execute_effects(terminal);
            sync_projected_state();
            if (state() == ReceiverSessionState::closed
                || state() == ReceiverSessionState::failed) return;
        }
    }
    if (reason == ReceiverStagedIngressStop::staleGeneration) {
        fail_transport("stale secure inbound generation");
    } else if (reason == ReceiverStagedIngressStop::routeFailure) {
        fail_transport("secure inbound route failed");
    } else if (reason == ReceiverStagedIngressStop::effectFailure) {
        fail_transport("secure inbound effect failed");
    } else {
        fail_transport("secure staged ingress rejected");
    }
}
#endif

}  // namespace superconnect
