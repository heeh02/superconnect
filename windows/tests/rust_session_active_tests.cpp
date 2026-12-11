#include "core/rust_session.hpp"

#include <cstdlib>
#include <iostream>
#include <span>
#include <string_view>

namespace {

using superconnect::RustSession;
using superconnect::RustSessionEffectBatch;
using superconnect::RustSessionEvent;

constexpr std::uint64_t kGeneration = 41;
constexpr std::uint8_t kLocalIdentity[] = {'w', 'i', 'n', '-', 'p', 'e', 'e', 'r'};
constexpr std::uint8_t kPeerIdentity[] = {'m', 'a', 'c', '-', 'p', 'e', 'e', 'r'};

void require(bool condition, std::string_view message) {
    if (!condition) {
        std::cerr << "FAIL: " << message << '\n';
        std::exit(1);
    }
}

const ScSessionEffectV1& only(const RustSessionEffectBatch& effects, std::uint32_t type) {
    require(effects.count == 1, "expected one Rust session effect");
    require(effects.values[0].type == type, "unexpected Rust session effect");
    return effects.values[0];
}

RustSessionEffectBatch apply(RustSession& session, RustSessionEvent event) {
    RustSessionEffectBatch effects;
    require(session.apply(event, effects) == SC_OK, "Rust session event applies");
    return effects;
}

RustSession make_session(std::uint32_t origin) {
    return RustSession(kGeneration, 2, 1, origin, kLocalIdentity);
}

std::pair<std::uint64_t, std::uint64_t> open(RustSession& session) {
    auto effects = apply(session, {.type = SC_SESSION_EVENT_START, .generation = kGeneration});
    require(effects.count == 2, "start emits transport and timer effects");
    require(effects.values[0].type == SC_SESSION_EFFECT_OPEN_TRANSPORT,
            "transport opens first");
    require(effects.values[1].type == SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER,
            "handshake timer arms second");
    const auto operation = effects.values[0].operation;
    const auto token = effects.values[1].timer_token;
    effects = apply(session, {
        .type = SC_SESSION_EVENT_TRANSPORT_OPENED,
        .generation = kGeneration,
        .operation = operation,
    });
    require(effects.count == 0, "responder transport open waits for hello");
    return {operation, token};
}

RustSessionEvent hello(std::uint64_t peerKey = 0, std::uint16_t authVersion = 0) {
    return {
        .type = SC_SESSION_EVENT_PEER_HELLO,
        .generation = kGeneration,
        .first = peerKey,
        .auth_version = authVersion,
        .identity = kPeerIdentity,
    };
}

void trusted_local_claims_before_ack_and_notifies_ready_once() {
    auto session = make_session(SC_SESSION_ORIGIN_TRUSTED_LOCAL);
    const auto [_, timer] = open(session);
    auto effects = apply(session, hello());
    const auto claim = only(effects, SC_SESSION_EFFECT_CLAIM_ADMISSION);

    effects = apply(session, {
        .type = SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED,
        .generation = kGeneration - 1,
        .operation = claim.operation,
        .first = 91,
    });
    require(effects.count == 0, "stale generation cannot submit an ack");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED,
        .generation = kGeneration,
        .operation = claim.operation,
        .first = 91,
    });
    const auto finalAck = only(effects, SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_FINAL_ACK_SUBMITTED,
        .generation = kGeneration,
        .operation = finalAck.operation,
        .flag = true,
    });
    const auto capability = only(effects, SC_SESSION_EFFECT_COMMIT_CAPABILITIES);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CAPABILITIES_COMMITTED,
        .generation = kGeneration,
        .operation = capability.operation,
        .flag = true,
    });
    require(effects.count == 2
                && effects.values[0].type == SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER
                && effects.values[0].timer_token == timer
                && effects.values[1].type == SC_SESSION_EFFECT_NOTIFY_READY,
            "ready cancels the exact timer and notifies once");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CAPABILITIES_COMMITTED,
        .generation = kGeneration,
        .operation = capability.operation,
        .flag = true,
    });
    require(effects.count == 0, "duplicate capability completion is idempotent");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_STREAMING_STARTED,
        .generation = kGeneration,
    });
    only(effects, SC_SESSION_EFFECT_NOTIFY_STREAMING);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_STREAMING_STARTED,
        .generation = kGeneration,
    });
    require(effects.count == 0, "streaming notification is emitted once");
}

void known_secret_mutual_auth_reaches_final_ack_only_after_claim() {
    auto session = make_session(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED);
    open(session);
    auto effects = apply(session, hello(0, 1));
    const auto load = only(effects, SC_SESSION_EFFECT_LOAD_CREDENTIAL);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CREDENTIAL_LOADED,
        .credential_state = SC_SESSION_CREDENTIAL_PRESENT,
        .generation = kGeneration,
        .operation = load.operation,
        .first = 100,
    });
    const auto challenge = only(effects, SC_SESSION_EFFECT_GENERATE_CHALLENGE);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CHALLENGE_GENERATED,
        .generation = kGeneration,
        .operation = challenge.operation,
        .first = 101,
    });
    only(effects, SC_SESSION_EFFECT_SEND_HELLO_ACK);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_PEER_AUTH,
        .generation = kGeneration,
        .first = 102,
        .second = 103,
    });
    const auto verify = only(effects, SC_SESSION_EFFECT_VERIFY_PEER_PROOF);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_PEER_PROOF_VERIFIED,
        .generation = kGeneration,
        .operation = verify.operation,
        .flag = true,
    });
    const auto claim = only(effects, SC_SESSION_EFFECT_CLAIM_ADMISSION);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED,
        .generation = kGeneration,
        .operation = claim.operation,
        .first = 92,
    });
    const auto mutual = only(effects, SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_MUTUAL_PROOF_CREATED,
        .generation = kGeneration,
        .operation = mutual.operation,
        .first = 104,
    });
    only(effects, SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK);
}

void enrollment_writes_credential_after_claim_and_before_ack() {
    auto session = make_session(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED);
    open(session);
    auto effects = apply(session, hello(200, 1));
    const auto load = only(effects, SC_SESSION_EFFECT_LOAD_CREDENTIAL);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CREDENTIAL_LOADED,
        .credential_state = SC_SESSION_CREDENTIAL_MISSING,
        .generation = kGeneration,
        .operation = load.operation,
    });
    const auto approval = only(effects, SC_SESSION_EFFECT_REQUEST_ENROLLMENT_APPROVAL);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_ENROLLMENT_APPROVED,
        .generation = kGeneration,
        .operation = approval.operation,
        .flag = true,
    });
    const auto prepare = only(effects, SC_SESSION_EFFECT_PREPARE_ENROLLMENT);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_ENROLLMENT_PREPARED,
        .generation = kGeneration,
        .operation = prepare.operation,
        .first = 201,
        .second = 202,
        .third = 203,
    });
    require(effects.count == 2
                && effects.values[0].type == SC_SESSION_EFFECT_SEND_HELLO_ACK
                && effects.values[1].type == SC_SESSION_EFFECT_SEND_ENROLLMENT,
            "enrollment material follows Rust ordering");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_PEER_AUTH,
        .generation = kGeneration,
        .first = 204,
        .second = 205,
    });
    const auto verify = only(effects, SC_SESSION_EFFECT_VERIFY_PEER_PROOF);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_PEER_PROOF_VERIFIED,
        .generation = kGeneration,
        .operation = verify.operation,
        .flag = true,
    });
    const auto claim = only(effects, SC_SESSION_EFFECT_CLAIM_ADMISSION);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED,
        .generation = kGeneration,
        .operation = claim.operation,
        .first = 93,
    });
    const auto write = only(effects, SC_SESSION_EFFECT_WRITE_CREDENTIAL);
    effects = apply(session, {
        .type = SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED,
        .generation = kGeneration,
        .operation = write.operation,
        .flag = true,
    });
    only(effects, SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF);
}

void stale_timer_and_terminal_are_idempotent() {
    auto session = make_session(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED);
    const auto [_, timer] = open(session);
    auto effects = apply(session, {
        .type = SC_SESSION_EVENT_TIMER_FIRED,
        .generation = kGeneration,
        .first = timer + 1,
    });
    require(effects.count == 0, "stale timer callback is ignored");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_TIMER_FIRED,
        .generation = kGeneration,
        .first = timer,
    });
    require(effects.count == 3
                && effects.values[0].type == SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER
                && effects.values[1].type == SC_SESSION_EFFECT_CLOSE_TRANSPORT
                && effects.values[2].type == SC_SESSION_EFFECT_NOTIFY_FATAL,
            "current timer makes one bounded terminal transaction");
    effects = apply(session, {
        .type = SC_SESSION_EVENT_TIMER_FIRED,
        .generation = kGeneration,
        .first = timer,
    });
    require(effects.count == 0, "duplicate terminal timer is idempotent");
}

}  // namespace

int main() {
    require(sc_windows_session_active_marker_v1() == 1,
            "Windows product links the active Rust session adapter");
    trusted_local_claims_before_ack_and_notifies_ready_once();
    known_secret_mutual_auth_reaches_final_ack_only_after_claim();
    enrollment_writes_credential_after_claim_and_before_ack();
    stale_timer_and_terminal_are_idempotent();
    std::cout << "Windows active Rust session tests passed\n";
    return 0;
}
