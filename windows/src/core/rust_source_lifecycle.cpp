#include "core/rust_source_lifecycle.hpp"

#include <algorithm>

namespace superconnect {

RustSourceLifecycle::RustSourceLifecycle(std::uint64_t firstGeneration) noexcept {
    ScSourceLifecycleConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.first_generation = firstGeneration;
    if (sc_source_lifecycle_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustSourceLifecycle::~RustSourceLifecycle() { close(); }

bool RustSourceLifecycle::available() const noexcept { return handle_ != nullptr; }

ScStatus RustSourceLifecycle::apply(
    std::uint32_t type, std::uint64_t generation, RustSourceLifecycleEffect& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScSourceLifecycleEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.generation = generation;
    std::array<ScSourceLifecycleEffectV1, SC_SOURCE_LIFECYCLE_MAX_EFFECTS> effects{};
    std::uint32_t count = 0;
    const auto status = sc_source_lifecycle_apply_v1(
        handle_, &event, effects.data(), static_cast<std::uint32_t>(effects.size()), &count);
    if (status != SC_OK || count > effects.size()) return status == SC_OK ? SC_INTERNAL_ERROR : status;
    if (count == 1) {
        output.type = effects[0].type;
        output.rejection = effects[0].rejection;
        output.generation = effects[0].generation;
    }
    return SC_OK;
}

ScStatus RustSourceLifecycle::start(RustSourceLifecycleEffect& output) noexcept {
    return apply(SC_SOURCE_LIFECYCLE_EVENT_START_REQUESTED, 0, output);
}

ScStatus RustSourceLifecycle::stop(RustSourceLifecycleEffect& output) noexcept {
    return apply(SC_SOURCE_LIFECYCLE_EVENT_STOP_REQUESTED, 0, output);
}

ScStatus RustSourceLifecycle::stop_drained(
    std::uint64_t generation, RustSourceLifecycleEffect& output
) noexcept {
    return apply(SC_SOURCE_LIFECYCLE_EVENT_STOP_DRAINED, generation, output);
}

bool RustSourceLifecycle::accepts_callback(std::uint64_t generation) const noexcept {
    if (handle_ == nullptr || generation == 0) return false;
    std::uint32_t accepted = 0;
    return sc_source_lifecycle_accepts_callback_v1(handle_, generation, &accepted) == SC_OK
        && accepted == 1;
}

ScStatus RustSourceLifecycle::snapshot(ScSourceLifecycleSnapshotV1& output) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_source_lifecycle_snapshot_v1(handle_, &output);
}

void RustSourceLifecycle::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_source_lifecycle_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect
