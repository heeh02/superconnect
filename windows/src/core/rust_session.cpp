#include "core/rust_session.hpp"

#include <algorithm>

namespace superconnect {
namespace {

bool copy_identity(
    ScSessionPeerIdentityV1& output,
    std::span<const std::uint8_t> identity
) {
    if (identity.empty() || identity.size() > SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1) {
        return false;
    }
    output.length = static_cast<std::uint32_t>(identity.size());
    std::copy(identity.begin(), identity.end(), output.bytes);
    return true;
}

void present(
    ScSessionEventV1& event,
    std::uint64_t bit,
    std::uint64_t value,
    std::uint64_t& field
) {
    if (value == 0) return;
    event.presence |= bit;
    field = value;
}

}  // namespace

bool decode_rust_session_event(
    const RustSessionEvent& input,
    ScSessionEventV1& event
) noexcept {
    if (input.generation == 0) return false;
    event = {};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = input.type;
    event.generation = input.generation;
    event.presence = SC_SESSION_FIELD_GENERATION;
    switch (input.type) {
    case SC_SESSION_EVENT_START:
    case SC_SESSION_EVENT_STREAMING_STARTED:
    case SC_SESSION_EVENT_CLOSE_REQUESTED:
    case SC_SESSION_EVENT_TRANSPORT_CLOSED:
    case SC_SESSION_EVENT_TRANSPORT_FAILED:
        return true;
    case SC_SESSION_EVENT_TRANSPORT_OPENED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        return input.operation != 0;
    case SC_SESSION_EVENT_PEER_HELLO:
        if (!copy_identity(event.peer_identity, input.identity)) return false;
        event.presence |= SC_SESSION_FIELD_IDENTITY;
        if (input.auth_version != 0) {
            event.presence |= SC_SESSION_FIELD_AUTH_VERSION;
            event.auth_version = input.auth_version;
        }
        present(
            event,
            SC_SESSION_FIELD_PEER_ENROLLMENT_KEY,
            input.first,
            event.peer_enrollment_key
        );
        return true;
    case SC_SESSION_EVENT_CREDENTIAL_LOADED:
        event.credential_state = input.credential_state;
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        if (input.credential_state == SC_SESSION_CREDENTIAL_PRESENT) {
            present(event, SC_SESSION_FIELD_CREDENTIAL, input.first, event.credential);
            return input.operation != 0 && input.first != 0;
        }
        return input.operation != 0
            && (input.credential_state == SC_SESSION_CREDENTIAL_MISSING
                || input.credential_state == SC_SESSION_CREDENTIAL_UNAVAILABLE);
    case SC_SESSION_EVENT_ENROLLMENT_APPROVED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        event.approved = input.flag ? 1 : 0;
        return input.operation != 0;
    case SC_SESSION_EVENT_ENROLLMENT_PREPARED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        present(
            event,
            SC_SESSION_FIELD_CANDIDATE_CREDENTIAL,
            input.first,
            event.candidate_credential
        );
        present(event, SC_SESSION_FIELD_CHALLENGE, input.second, event.challenge);
        present(event, SC_SESSION_FIELD_ENVELOPE, input.third, event.envelope);
        return input.operation != 0 && input.first != 0 && input.second != 0
            && input.third != 0;
    case SC_SESSION_EVENT_CHALLENGE_GENERATED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        present(event, SC_SESSION_FIELD_CHALLENGE, input.first, event.challenge);
        return input.operation != 0 && input.first != 0;
    case SC_SESSION_EVENT_PEER_AUTH:
        present(event, SC_SESSION_FIELD_PROOF, input.first, event.proof);
        present(
            event,
            SC_SESSION_FIELD_PEER_CHALLENGE,
            input.second,
            event.peer_challenge
        );
        return input.first != 0 && input.second != 0;
    case SC_SESSION_EVENT_PEER_PROOF_VERIFIED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        event.valid = input.flag ? 1 : 0;
        return input.operation != 0;
    case SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        present(
            event,
            SC_SESSION_FIELD_ADMISSION_CLAIM,
            input.first,
            event.admission_claim
        );
        return input.operation != 0 && input.first != 0;
    case SC_SESSION_EVENT_ADMISSION_CLAIM_FAILED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        return input.operation != 0;
    case SC_SESSION_EVENT_MUTUAL_PROOF_CREATED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        present(event, SC_SESSION_FIELD_PROOF, input.first, event.proof);
        return input.operation != 0 && input.first != 0;
    case SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED:
    case SC_SESSION_EVENT_FINAL_ACK_SUBMITTED:
    case SC_SESSION_EVENT_CAPABILITIES_COMMITTED:
        present(event, SC_SESSION_FIELD_OPERATION, input.operation, event.operation);
        event.success = input.flag ? 1 : 0;
        return input.operation != 0;
    case SC_SESSION_EVENT_TIMER_FIRED:
        present(event, SC_SESSION_FIELD_TIMER_TOKEN, input.first, event.timer_token);
        return input.first != 0;
    default:
        return false;
    }
}

RustSession::RustSession(
    std::uint64_t generation,
    std::uint64_t firstOperation,
    std::uint64_t localEnrollmentKey,
    std::uint32_t origin,
    std::span<const std::uint8_t> localIdentity
) : generation_(generation) {
    ScSessionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.generation = generation;
    config.first_operation_id = firstOperation;
    config.local_enrollment_key = localEnrollmentKey;
    config.side = SC_SESSION_SIDE_RESPONDER;
    config.media_role = SC_SESSION_MEDIA_ROLE_RECEIVER;
    config.origin = origin;
    if (!copy_identity(config.local_identity, localIdentity)
        || sc_session_new_v1(&config, &handle_) != SC_OK) {
        handle_ = nullptr;
        generation_ = 0;
    }
}

RustSession::~RustSession() {
    close();
}

bool RustSession::available() const noexcept {
    return handle_ != nullptr;
}

std::uint64_t RustSession::generation() const noexcept {
    return generation_;
}

ScStatus RustSession::apply(
    const RustSessionEvent& input,
    RustSessionEffectBatch& output
) noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    ScSessionEventV1 event{};
    if (!decode_rust_session_event(input, event)) return SC_INVALID_ARGUMENT;
    std::uint32_t written = 0;
    std::uint32_t needed = 0;
    const auto status = sc_session_apply_v1(
        handle_,
        &event,
        output.values.data(),
        static_cast<std::uint32_t>(output.values.size()),
        &written,
        &needed
    );
    if (status == SC_OK) output.count = written;
    return status;
}

ScStatus RustSession::snapshot(ScSessionSnapshotV1& output) const noexcept {
    output = {};
    if (handle_ == nullptr) return SC_INVALID_ARGUMENT;
    output.struct_size = sizeof(output);
    output.api_version = SC_API_VERSION_V1;
    return sc_session_snapshot_v1(handle_, &output);
}

void RustSession::close() noexcept {
    if (handle_ == nullptr) return;
    static_cast<void>(sc_session_free_v1(handle_));
    handle_ = nullptr;
    generation_ = 0;
}

}  // namespace superconnect

extern "C" std::uint32_t sc_windows_session_active_marker_v1(void) {
    return 1;
}
