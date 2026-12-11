#include "core/rust_media_ledger.hpp"

namespace superconnect {

RustMediaLedger::RustMediaLedger(
    std::uint64_t streamGeneration,
    std::uint64_t firstToken,
    std::uint32_t maxPending
) noexcept {
    ScMediaLedgerConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.max_pending = maxPending;
    config.stream_generation = streamGeneration;
    config.first_token = firstToken;
    if (sc_media_ledger_new_v1(&config, &handle_) != SC_OK) handle_ = nullptr;
}

RustMediaLedger::~RustMediaLedger() { close(); }

bool RustMediaLedger::available() const noexcept { return handle_ != nullptr; }

ScStatus RustMediaLedger::record_encoded(
    std::uint64_t generation,
    std::uint64_t sourceFrameId,
    std::uint64_t encodedBytes,
    std::uint64_t encodedAt,
    std::uint64_t& token,
    bool& accepted
) noexcept {
    token = 0;
    accepted = false;
    if (handle_ == nullptr || generation == 0 || sourceFrameId == 0) return SC_INVALID_ARGUMENT;
    ScMediaLedgerEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_MEDIA_LEDGER_EVENT_ENCODED;
    event.stream_generation = generation;
    event.source_frame_id = sourceFrameId;
    event.encoded_bytes = encodedBytes;
    event.encoded_at = encodedAt;
    ScMediaLedgerOutcomeV1 outcome{};
    outcome.struct_size = sizeof(outcome);
    outcome.api_version = SC_API_VERSION_V1;
    const auto status = sc_media_ledger_apply_v1(handle_, &event, &outcome);
    if (status != SC_OK) return status;
    if (outcome.type == SC_MEDIA_LEDGER_OUTCOME_ERROR) return SC_INTERNAL_ERROR;
    token = outcome.token;
    accepted = outcome.type == SC_MEDIA_LEDGER_OUTCOME_ENCODED_PENDING;
    return SC_OK;
}

ScStatus RustMediaLedger::record_terminal(
    std::uint64_t generation,
    std::uint64_t token,
    std::uint32_t terminal,
    std::uint32_t dropReason
) noexcept {
    if (handle_ == nullptr || generation == 0 || token == 0) return SC_INVALID_ARGUMENT;
    if (terminal == SC_MEDIA_LEDGER_TERMINAL_DROPPED && dropReason == 0) {
        return SC_INVALID_ARGUMENT;
    }
    if (terminal != SC_MEDIA_LEDGER_TERMINAL_RELIABLE_SUBMITTED
        && terminal != SC_MEDIA_LEDGER_TERMINAL_AUXILIARY_SUBMITTED
        && terminal != SC_MEDIA_LEDGER_TERMINAL_DROPPED) {
        return SC_INVALID_ARGUMENT;
    }
    ScMediaLedgerEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_MEDIA_LEDGER_EVENT_TERMINAL;
    event.terminal = terminal;
    event.drop_reason = dropReason;
    event.stream_generation = generation;
    event.token = token;
    ScMediaLedgerOutcomeV1 outcome{};
    outcome.struct_size = sizeof(outcome);
    outcome.api_version = SC_API_VERSION_V1;
    const auto status = sc_media_ledger_apply_v1(handle_, &event, &outcome);
    if (status == SC_OK && outcome.type == SC_MEDIA_LEDGER_OUTCOME_ERROR) {
        return SC_INTERNAL_ERROR;
    }
    return status;
}

ScStatus RustMediaLedger::advance_generation(
    std::uint64_t generation, std::uint32_t change
) noexcept {
    if (handle_ == nullptr || generation == 0) return SC_INVALID_ARGUMENT;
    if (change != SC_MEDIA_LEDGER_CHANGE_SESSION_RESET
        && change != SC_MEDIA_LEDGER_CHANGE_RECONFIGURED
        && change != SC_MEDIA_LEDGER_CHANGE_DISCONNECTED) {
        return SC_INVALID_ARGUMENT;
    }
    ScMediaLedgerEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = SC_MEDIA_LEDGER_EVENT_GENERATION_CHANGED;
    event.generation_change = change;
    event.stream_generation = generation;
    ScMediaLedgerOutcomeV1 outcome{};
    outcome.struct_size = sizeof(outcome);
    outcome.api_version = SC_API_VERSION_V1;
    const auto status = sc_media_ledger_apply_v1(handle_, &event, &outcome);
    if (status == SC_OK && outcome.type == SC_MEDIA_LEDGER_OUTCOME_ERROR) {
        return SC_INTERNAL_ERROR;
    }
    return status;
}

ScStatus RustMediaLedger::snapshot(ScMediaLedgerSnapshotV1& output) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_media_ledger_snapshot_v1(handle_, &output);
}

void RustMediaLedger::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_media_ledger_free_v1(handle_));
    handle_ = nullptr;
}

}  // namespace superconnect
