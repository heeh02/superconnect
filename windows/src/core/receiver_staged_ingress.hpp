#pragma once

#include "core/rust_secure_connection.hpp"

#include <cstddef>
#include <cstdint>
#include <functional>
#include <span>

namespace superconnect {

enum class ReceiverStagedRouteResult : std::uint8_t {
    completed,
    routeFailure,
    effectFailure,
    staleGeneration,
    terminal,
};

enum class ReceiverStagedIngressStop : std::uint8_t {
    none,
    runtimeFailure,
    routeFailure,
    effectFailure,
    staleGeneration,
    terminal,
};

struct ReceiverStagedIngressOutcome final {
    ReceiverStagedIngressStop stop = ReceiverStagedIngressStop::none;
    ScStatus status = SC_OK;
    std::size_t routedFrames = 0;

    [[nodiscard]] bool drained() const noexcept {
        return stop == ReceiverStagedIngressStop::none && status == SC_OK;
    }
};

using ReceiverStagedRoute = std::function<ReceiverStagedRouteResult(
    const RustSecureInboundFrame&)>;
using ReceiverStagedStop = std::function<void(ReceiverStagedIngressStop, ScStatus)>;

/// Feeds one socket read, routes one consumed Core view, completes every synchronous platform
/// effect in `route`, then and only then advances decoder-cached bytes with an empty push.
[[nodiscard]] ReceiverStagedIngressOutcome run_receiver_staged_ingress(
    SecureConnectionIngressRuntime& runtime,
    std::span<const std::uint8_t> socketBytes,
    const ReceiverStagedRoute& route,
    const ReceiverStagedStop& stop
) noexcept;

}  // namespace superconnect
