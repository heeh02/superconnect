#include "core/receiver_staged_ingress.hpp"

namespace superconnect {
namespace {

ReceiverStagedIngressStop stop_for(ReceiverStagedRouteResult result) noexcept {
    switch (result) {
    case ReceiverStagedRouteResult::completed: return ReceiverStagedIngressStop::none;
    case ReceiverStagedRouteResult::routeFailure:
        return ReceiverStagedIngressStop::routeFailure;
    case ReceiverStagedRouteResult::effectFailure:
        return ReceiverStagedIngressStop::effectFailure;
    case ReceiverStagedRouteResult::staleGeneration:
        return ReceiverStagedIngressStop::staleGeneration;
    case ReceiverStagedRouteResult::terminal: return ReceiverStagedIngressStop::terminal;
    }
    return ReceiverStagedIngressStop::routeFailure;
}

void stop_owner(
    SecureConnectionIngressRuntime& runtime,
    const ReceiverStagedStop& stop,
    ReceiverStagedIngressStop reason,
    ScStatus status
) noexcept {
    if (stop) {
        try {
            stop(reason, status);
        } catch (...) {
        }
    }
    runtime.close();
}

}  // namespace

ReceiverStagedIngressOutcome run_receiver_staged_ingress(
    SecureConnectionIngressRuntime& runtime,
    std::span<const std::uint8_t> socketBytes,
    const ReceiverStagedRoute& route,
    const ReceiverStagedStop& stop
) noexcept {
    bool firstPush = true;
    std::size_t routedFrames = 0;
    RustSecureInboundFrame frame;
    for (;;) {
        const auto status = runtime.push_stage(
            firstPush ? socketBytes : std::span<const std::uint8_t>{}, frame);
        firstPush = false;
        if (status == SC_NO_FRAME) {
            frame.zeroize();
            return {.routedFrames = routedFrames};
        }
        if (status != SC_OK || frame.inboundGeneration == 0) {
            frame.zeroize();
            const auto failure = status == SC_OK ? SC_INTERNAL_ERROR : status;
            stop_owner(runtime, stop, ReceiverStagedIngressStop::runtimeFailure, failure);
            return {ReceiverStagedIngressStop::runtimeFailure, failure, routedFrames};
        }

        auto routeResult = ReceiverStagedRouteResult::routeFailure;
        if (route) {
            try {
                routeResult = route(frame);
            } catch (...) {
                routeResult = ReceiverStagedRouteResult::routeFailure;
            }
        }
        ++routedFrames;
        frame.zeroize();
        const auto reason = stop_for(routeResult);
        if (reason != ReceiverStagedIngressStop::none) {
            stop_owner(runtime, stop, reason, SC_OK);
            return {reason, SC_OK, routedFrames};
        }
    }
}

}  // namespace superconnect
