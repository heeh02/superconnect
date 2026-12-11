#include "core/rust_listener_lifecycle.hpp"

#include <algorithm>

namespace superconnect {

RustListenerLifecycle::RustListenerLifecycle(
    bool wiredEnabled,
    std::span<const std::uint64_t> retryDelaysMs,
    std::uint64_t firstOperationId
) noexcept {
    if (retryDelaysMs.empty() || retryDelaysMs.size() > SC_LISTENER_MAX_BACKOFF_STEPS) return;
    ScListenerLifecycleConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.wired_enabled = wiredEnabled ? 1U : 0U;
    config.retry_delay_count = static_cast<std::uint32_t>(retryDelaysMs.size());
    config.first_operation_id = firstOperationId;
    std::copy(retryDelaysMs.begin(), retryDelaysMs.end(), config.retry_delays_ms);
    if (sc_listener_lifecycle_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustListenerLifecycle::~RustListenerLifecycle() {
    close();
}

bool RustListenerLifecycle::available() const noexcept {
    return handle_ != nullptr;
}

ScStatus RustListenerLifecycle::apply(
    const RustListenerLifecycleEvent& input,
    RustListenerLifecycleEffectBatch& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScListenerLifecycleEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.route = input.route;
    event.endpoint_generation = input.endpointGeneration;
    event.attempt_id = input.attemptId;
    event.timer_token = input.timerToken;
    std::uint32_t count = 0;
    const auto status = sc_listener_lifecycle_apply_v1(
        handle_, &event, output.values.data(),
        static_cast<std::uint32_t>(output.values.size()), &count
    );
    if (status != SC_OK || count > output.values.size()) {
        output = {};
        return status == SC_OK ? SC_INTERNAL_ERROR : status;
    }
    output.count = count;
    return SC_OK;
}

ScStatus RustListenerLifecycle::snapshot(ScListenerLifecycleSnapshotV1& output) const noexcept {
    output = {};
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    return sc_listener_lifecycle_snapshot_v1(handle_, &output);
}

void RustListenerLifecycle::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_listener_lifecycle_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect

extern "C" SC_WINDOWS_LISTENER_EXPORT std::uint32_t
sc_windows_listener_lifecycle_active_marker_v1(void) {
    return 1;
}
