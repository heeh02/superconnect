#pragma once

#include "core/rust_input_ownership.hpp"

#include <cstdint>
#include <deque>
#include <functional>
#include <string>
#include <string_view>

namespace superconnect {

enum class InputOwnershipState : std::uint8_t {
    local = SC_INPUT_OWNERSHIP_STATE_LOCAL,
    arming = SC_INPUT_OWNERSHIP_STATE_ARMING,
    remote = SC_INPUT_OWNERSHIP_STATE_REMOTE,
    releasing = SC_INPUT_OWNERSHIP_STATE_RELEASING,
};

enum class InputOwnershipKind : std::uint8_t {
    key = SC_INPUT_OWNERSHIP_KIND_KEY,
    pointer = SC_INPUT_OWNERSHIP_KIND_POINTER,
};

struct InputOwnershipDriverCallbacks {
    std::function<void(std::uint64_t generation, std::uint64_t driverId)> installDriver;
    std::function<void(
        std::uint64_t generation,
        std::uint64_t resetId,
        std::string_view reason
    )> sendRemoteReset;
    std::function<void(std::uint64_t generation, std::uint64_t driverId)> releaseDriver;
    std::function<void(std::uint64_t generation, InputOwnershipState)> ownershipChanged;
    std::function<void(std::uint64_t generation, std::uint32_t reason)> fatal;
};

/// Serial native effect executor for typed Rust input ownership. Completion
/// callbacks may be synchronous or deferred; operation IDs and generation make
/// late platform callbacks harmless.
class InputOwnershipDriver final {
public:
    explicit InputOwnershipDriver(
        InputOwnershipDriverCallbacks callbacks,
        std::uint64_t firstActionId = 1
    ) noexcept;

    InputOwnershipDriver(const InputOwnershipDriver&) = delete;
    InputOwnershipDriver& operator=(const InputOwnershipDriver&) = delete;

    [[nodiscard]] bool available() const noexcept;
    [[nodiscard]] InputOwnershipState state() const noexcept { return state_; }
    [[nodiscard]] std::uint64_t generation() const noexcept { return generation_; }

    void begin(std::uint64_t generation);
    [[nodiscard]] bool route_input(InputOwnershipKind kind);
    void escape(std::string reason);
    void release_requested(std::string reason);
    void connection_lost(std::uint64_t generation, std::string reason);
    void driver_ready(std::uint64_t generation, std::uint64_t driverId);
    void driver_failed(std::uint64_t generation, std::uint64_t driverId);
    void driver_released(std::uint64_t generation, std::uint64_t driverId);
    void reset_send_settled(
        std::uint64_t generation,
        std::uint64_t resetId,
        bool transportAvailable
    );

private:
    struct PendingEvent {
        RustInputOwnershipEvent event;
        bool* forwarded = nullptr;
    };

    void release_event(std::uint32_t type, std::uint64_t generation, std::string reason);
    void submit(RustInputOwnershipEvent event, bool* forwarded = nullptr);
    void drain();
    void execute(const RustInputOwnershipEffectBatch& effects, bool* forwarded);
    void fail_closed(std::uint64_t generation);

    RustInputOwnership core_;
    InputOwnershipDriverCallbacks callbacks_;
    std::deque<PendingEvent> pending_;
    std::string releaseReason_;
    InputOwnershipState state_ = InputOwnershipState::local;
    std::uint64_t generation_ = 0;
    std::uint64_t nextInputSequence_ = 1;
    std::uint64_t activeDriverId_ = 0;
    bool dispatching_ = false;
    bool failedClosed_ = false;
};

}  // namespace superconnect
