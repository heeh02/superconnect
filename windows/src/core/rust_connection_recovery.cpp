#include "core/rust_connection_recovery.hpp"

#include <algorithm>

namespace superconnect {

RustConnectionRecovery::RustConnectionRecovery(
    std::uint64_t firstRequestId,
    std::uint64_t recoveryWindowMs
) noexcept {
    ScConnectionRecoveryConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.retry_delay_count = 4;
    config.recovery_window_ms = recoveryWindowMs;
    config.first_request_id = firstRequestId;
    config.retry_delays_ms[0] = 250;
    config.retry_delays_ms[1] = 500;
    config.retry_delays_ms[2] = 1'000;
    config.retry_delays_ms[3] = 2'000;
    if (sc_connection_recovery_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustConnectionRecovery::~RustConnectionRecovery() { close(); }

bool RustConnectionRecovery::available() const noexcept { return handle_ != nullptr; }

ScStatus RustConnectionRecovery::apply(
    std::uint32_t type,
    std::uint32_t value,
    std::uint64_t generation,
    std::uint64_t endpoint,
    std::uint64_t attempt,
    std::uint64_t timer,
    std::uint64_t session,
    RustConnectionRecoveryEffects& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScConnectionRecoveryEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.value = value;
    event.generation = generation;
    event.endpoint_id = endpoint;
    event.attempt_id = attempt;
    event.timer_token = timer;
    event.session_generation = session;
    std::array<ScConnectionRecoveryEffectV1, SC_CONNECTION_MAX_EFFECTS> effects{};
    std::uint32_t count = 0;
    const auto status = sc_connection_recovery_apply_v1(
        handle_, &event, effects.data(), static_cast<std::uint32_t>(effects.size()), &count);
    if (status != SC_OK || count > effects.size()) {
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    output.count = count;
    for (std::size_t index = 0; index < output.count; ++index) {
        const auto& effect = effects[index];
        output.values[index] = {
            effect.type,
            effect.value,
            effect.generation,
            effect.endpoint_id,
            effect.attempt_id,
            effect.timer_token,
            effect.session_generation,
            effect.delay_ms,
        };
    }
    return SC_OK;
}

ScStatus RustConnectionRecovery::start(RustConnectionRecoveryEffects& output) noexcept {
    return apply(SC_CONNECTION_EVENT_START, 0, 0, 0, 0, 0, 0, output);
}

ScStatus RustConnectionRecovery::path_changed(
    std::uint64_t generation,
    bool availablePath,
    bool defaultRouteReady,
    RustConnectionRecoveryEffects& output
) noexcept {
    const auto path = !availablePath
        ? SC_CONNECTION_PATH_UNAVAILABLE
        : (defaultRouteReady
               ? SC_CONNECTION_PATH_AVAILABLE_WITH_DEFAULT
               : SC_CONNECTION_PATH_AVAILABLE_PREFERRED_ONLY);
    return apply(SC_CONNECTION_EVENT_PATH_CHANGED, path, generation, 0, 0, 0, 0, output);
}

ScStatus RustConnectionRecovery::endpoint_observed(
    std::uint64_t discoveryGeneration,
    std::uint64_t endpoint,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(
        SC_CONNECTION_EVENT_ENDPOINT_OBSERVED, 0, discoveryGeneration, endpoint,
        0, 0, 0, output);
}

ScStatus RustConnectionRecovery::dial_started(
    std::uint64_t attempt,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_DIAL_STARTED, 0, 0, 0, attempt, 0, 0, output);
}

ScStatus RustConnectionRecovery::dial_succeeded(
    std::uint64_t attempt,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_DIAL_SUCCEEDED, 0, 0, 0, attempt, 0, 0, output);
}

ScStatus RustConnectionRecovery::dial_failed(
    std::uint64_t attempt,
    std::uint32_t failure,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_DIAL_FAILED, failure, 0, 0, attempt, 0, 0, output);
}

ScStatus RustConnectionRecovery::timer_fired(
    std::uint64_t token,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_TIMER_FIRED, 0, 0, 0, 0, token, 0, output);
}

ScStatus RustConnectionRecovery::connection_lost(
    std::uint64_t session,
    std::uint32_t failure,
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_CONNECTION_LOST, failure, 0, 0, 0, 0, session, output);
}

ScStatus RustConnectionRecovery::user_disconnected(
    RustConnectionRecoveryEffects& output
) noexcept {
    return apply(SC_CONNECTION_EVENT_USER_DISCONNECTED, 0, 0, 0, 0, 0, 0, output);
}

ScStatus RustConnectionRecovery::snapshot(
    ScConnectionRecoverySnapshotV1& output
) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_connection_recovery_snapshot_v1(handle_, &output);
}

void RustConnectionRecovery::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_connection_recovery_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect
