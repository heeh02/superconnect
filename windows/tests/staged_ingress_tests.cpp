#include "core/receiver_staged_ingress.hpp"

#include <algorithm>
#include <array>
#include <cstdint>
#include <cstdlib>
#include <iostream>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace {

using namespace superconnect;

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

bool all_zero(const std::uint8_t* bytes, std::size_t size) {
    return bytes != nullptr
        && std::all_of(bytes, bytes + size, [](std::uint8_t value) { return value == 0; });
}

class FakeStagedRuntime final : public SecureConnectionIngressRuntime {
public:
    enum class EmptyBehavior : std::uint8_t { nextFrame, failure };

    FakeStagedRuntime(std::vector<std::string>& order, bool& recordsActive,
                      EmptyBehavior behavior = EmptyBehavior::nextFrame)
        : order_(order), recordsActive_(recordsActive), behavior_(behavior) {}

    ScStatus push_stage(
        std::span<const std::uint8_t> bytes,
        RustSecureInboundFrame& output
    ) noexcept override {
        if (closed_) return SC_INVALID_ARGUMENT;
        if (stage_ != 0) {
            if (!bytes.empty()) acceptedSocketBytesOnce_ = false;
            ++emptyPushes_;
            order_.emplace_back("push-empty");
            if (previousPayload_ != nullptr) {
                payloadWipedBeforeAdvance_ = payloadWipedBeforeAdvance_
                    && all_zero(previousPayload_, previousPayloadSize_);
            }
        } else {
            acceptedSocketBytesOnce_ = !bytes.empty();
            order_.emplace_back("push-socket-bytes");
        }
        output.zeroize();
        output.payload.clear();

        if (stage_ == 0) {
            output.channel = 0;
            output.inboundGeneration = 1;
            output.payload = {0xA1, 0x01};
            order_.emplace_back("expose-transition");
            order_.emplace_back("consume-transition-view");
            ++stage_;
            return SC_OK;
        }
        if (stage_ == 1 && behavior_ == EmptyBehavior::failure) {
            order_.emplace_back("empty-push-failed");
            ++stage_;
            return SC_INTERNAL_ERROR;
        }
        if (stage_ == 1) {
            capabilityExposedAfterRecordsActive_ = recordsActive_;
            output.channel = 0;
            output.inboundGeneration = 2;
            output.payload = {0xC2, 0x02};
            order_.emplace_back("expose-encrypted-capability");
            order_.emplace_back("consume-capability-view");
            ++stage_;
            return SC_OK;
        }
        order_.emplace_back("no-frame");
        ++stage_;
        return SC_NO_FRAME;
    }

    void close() noexcept override {
        ++closeCount_;
        closed_ = true;
        order_.emplace_back("close-owner");
    }

    void observe_routed(const RustSecureInboundFrame& frame) noexcept {
        previousPayload_ = frame.payload.data();
        previousPayloadSize_ = frame.payload.size();
    }

    [[nodiscard]] bool payload_wiped_now() const noexcept {
        return all_zero(previousPayload_, previousPayloadSize_);
    }

    [[nodiscard]] bool accepted_socket_bytes_once() const noexcept {
        return acceptedSocketBytesOnce_;
    }
    [[nodiscard]] bool payload_wiped_before_advance() const noexcept {
        return payloadWipedBeforeAdvance_;
    }
    [[nodiscard]] bool capability_exposed_after_records_active() const noexcept {
        return capabilityExposedAfterRecordsActive_;
    }
    [[nodiscard]] std::size_t empty_pushes() const noexcept { return emptyPushes_; }
    [[nodiscard]] std::size_t close_count() const noexcept { return closeCount_; }

private:
    std::vector<std::string>& order_;
    bool& recordsActive_;
    EmptyBehavior behavior_;
    const std::uint8_t* previousPayload_ = nullptr;
    std::size_t previousPayloadSize_ = 0;
    std::size_t stage_ = 0;
    std::size_t emptyPushes_ = 0;
    std::size_t closeCount_ = 0;
    bool acceptedSocketBytesOnce_ = true;
    bool payloadWipedBeforeAdvance_ = true;
    bool capabilityExposedAfterRecordsActive_ = false;
    bool closed_ = false;
};

void coalesced_transition_routes_before_empty_push() {
    std::vector<std::string> order;
    bool recordsActive = false;
    FakeStagedRuntime runtime(order, recordsActive);
    const std::array<std::uint8_t, 4> coalescedRead{0x10, 0x11, 0x12, 0x13};

    const auto outcome = run_receiver_staged_ingress(
        runtime, coalescedRead,
        [&](const RustSecureInboundFrame& frame) {
            runtime.observe_routed(frame);
            if (frame.inboundGeneration == 1) {
                order.emplace_back("route-transition");
                order.emplace_back("complete-session-effects");
                order.emplace_back("complete-record-effects");
                order.emplace_back("complete-final-ack-write");
                recordsActive = true;
                order.emplace_back("records-active");
            } else {
                require(recordsActive,
                        "encrypted capability routes only after Records active");
                order.emplace_back("route-encrypted-capability");
            }
            return ReceiverStagedRouteResult::completed;
        },
        [](ReceiverStagedIngressStop, ScStatus) {}
    );

    const std::vector<std::string> expected{
        "push-socket-bytes", "expose-transition", "consume-transition-view",
        "route-transition", "complete-session-effects", "complete-record-effects",
        "complete-final-ack-write", "records-active", "push-empty",
        "expose-encrypted-capability", "consume-capability-view",
        "route-encrypted-capability", "push-empty", "no-frame",
    };
    require(outcome.drained() && outcome.routedFrames == 2,
            "coalesced read drains exactly through staged frames");
    require(order == expected,
            "transition route/effects completion precedes empty push and capability route");
    require(runtime.accepted_socket_bytes_once(),
            "only the first stage receives socket bytes");
    require(runtime.payload_wiped_before_advance(),
            "each routed payload is wiped before the next empty push");
    require(runtime.capability_exposed_after_records_active(),
            "encrypted capability is exposed only after Records active");
    require(runtime.close_count() == 0, "successful staged drain retains its runtime owner");
}

void route_and_terminal_failures_stop_before_next_frame() {
    const std::array cases{
        ReceiverStagedRouteResult::routeFailure,
        ReceiverStagedRouteResult::effectFailure,
        ReceiverStagedRouteResult::staleGeneration,
        ReceiverStagedRouteResult::terminal,
    };
    const std::array expectedStops{
        ReceiverStagedIngressStop::routeFailure,
        ReceiverStagedIngressStop::effectFailure,
        ReceiverStagedIngressStop::staleGeneration,
        ReceiverStagedIngressStop::terminal,
    };
    const std::array<std::uint8_t, 2> coalescedRead{0x20, 0x21};
    for (std::size_t index = 0; index < cases.size(); ++index) {
        std::vector<std::string> order;
        bool recordsActive = false;
        bool wipedAtStop = false;
        std::size_t stopCalls = 0;
        FakeStagedRuntime runtime(order, recordsActive);
        const auto outcome = run_receiver_staged_ingress(
            runtime, coalescedRead,
            [&](const RustSecureInboundFrame& frame) {
                runtime.observe_routed(frame);
                order.emplace_back("route-first-frame");
                return cases[index];
            },
            [&](ReceiverStagedIngressStop reason, ScStatus status) {
                ++stopCalls;
                wipedAtStop = runtime.payload_wiped_now();
                require(reason == expectedStops[index] && status == SC_OK,
                        "route stop reason remains typed");
            }
        );
        require(outcome.stop == expectedStops[index] && outcome.routedFrames == 1,
                "route failure or terminal stops the staged drain");
        require(stopCalls == 1 && wipedAtStop,
                "current frame is wiped before stop completion");
        require(runtime.empty_pushes() == 0
                    && !runtime.capability_exposed_after_records_active(),
                "no later frame is exposed after route failure or terminal");
        require(runtime.close_count() == 1,
                "the exact failing ingress runtime owner closes once");
    }
}

void empty_push_failure_stops_and_closes_owner() {
    std::vector<std::string> order;
    bool recordsActive = false;
    bool stopped = false;
    FakeStagedRuntime runtime(
        order, recordsActive, FakeStagedRuntime::EmptyBehavior::failure);
    const std::array<std::uint8_t, 2> coalescedRead{0x30, 0x31};
    const auto outcome = run_receiver_staged_ingress(
        runtime, coalescedRead,
        [&](const RustSecureInboundFrame& frame) {
            runtime.observe_routed(frame);
            order.emplace_back("route-transition");
            recordsActive = true;
            order.emplace_back("records-active");
            return ReceiverStagedRouteResult::completed;
        },
        [&](ReceiverStagedIngressStop reason, ScStatus status) {
            stopped = reason == ReceiverStagedIngressStop::runtimeFailure
                && status == SC_INTERNAL_ERROR;
        }
    );
    require(outcome.stop == ReceiverStagedIngressStop::runtimeFailure && stopped,
            "empty push failure remains typed and terminal");
    require(runtime.payload_wiped_before_advance(),
            "first frame is wiped before the failing empty push");
    require(runtime.empty_pushes() == 1 && runtime.close_count() == 1,
            "empty push failure stops drain and closes the exact owner");
    require(!runtime.capability_exposed_after_records_active(),
            "empty push failure cannot route the cached capability");
}

}  // namespace

int main() {
    coalesced_transition_routes_before_empty_push();
    route_and_terminal_failures_stop_before_next_frame();
    empty_push_failure_stops_and_closes_owner();
    std::cout << "ok: Windows secure ingress is single-frame staged and fail-closed\n";
}
