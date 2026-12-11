#include "AndroidSessionBridge.h"

#include <array>
#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace session = superconnect::android_session;

namespace {

const ScSessionEffectV1& Effect(const session::Effects& effects, std::size_t index) {
    return effects.values[index].session_effect;
}

session::Effects Apply(session::Handle* handle, std::uint32_t type, std::uint64_t generation,
                       std::uint64_t operation = 0, std::uint64_t first = 0,
                       std::uint64_t second = 0, std::uint64_t third = 0,
                       bool flag = false, std::uint32_t credential_state = 0,
                       std::uint16_t auth_version = 0,
                       const std::uint8_t* identity = nullptr, std::size_t identity_length = 0) {
    session::Effects effects{};
    const session::Event event{type, credential_state, generation, operation, first, second, third,
                               auth_version, flag, identity, identity_length};
    if (session::Apply(handle, event, &effects) != SC_OK) effects.written = 99;
    return effects;
}

bool TrustedTrace() {
    const std::array<std::uint8_t, 3> local{'p', 'a', 'd'};
    const std::array<std::uint8_t, 3> peer{'m', 'a', 'c'};
    session::Handle* handle = nullptr;
    if (session::New(41, 200, 60, SC_SESSION_ORIGIN_TRUSTED_LOCAL,
                     SC_SESSION_SIDE_RESPONDER, SC_SESSION_MEDIA_ROLE_RECEIVER,
                     local.data(), local.size(),
                     &handle) != SC_OK) return false;
    auto out = Apply(handle, SC_SESSION_EVENT_START, 41);
    if (out.written != 2 || Effect(out, 0).type != SC_SESSION_EFFECT_OPEN_TRANSPORT ||
        Effect(out, 1).type != SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER) return false;
    const auto transport = Effect(out, 0).operation;
    const auto timer = Effect(out, 1).timer_token;
    if (Apply(handle, SC_SESSION_EVENT_TRANSPORT_OPENED, 41, transport).written != 0) return false;
    out = Apply(handle, SC_SESSION_EVENT_PEER_HELLO, 41, 0, 0, 0, 0, false, 0, 0,
                peer.data(), peer.size());
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_CLAIM_ADMISSION) return false;
    out = Apply(handle, SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 41,
                Effect(out, 0).operation, 91);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK)
        return false;
    out = Apply(handle, SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 41, Effect(out, 0).operation,
                0, 0, 0, true);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_COMMIT_CAPABILITIES)
        return false;
    out = Apply(handle, SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 41, Effect(out, 0).operation,
                0, 0, 0, true);
    if (out.written != 2 || Effect(out, 0).type != SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER ||
        Effect(out, 0).timer_token != timer || Effect(out, 1).type != SC_SESSION_EFFECT_NOTIFY_READY)
        return false;
    if (Apply(handle, SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 41, 204, 0, 0, 0, true).written != 0)
        return false;
    if (Apply(handle, SC_SESSION_EVENT_TRANSPORT_CLOSED, 40).written != 0) return false;
    out = Apply(handle, SC_SESSION_EVENT_TRANSPORT_CLOSED, 41);
    if (out.written != 3 || Effect(out, 0).type != SC_SESSION_EFFECT_RELEASE_ADMISSION ||
        out.values[1].type != SC_SECURE_CONNECTION_EFFECT_DISPOSE_RECORDS_V1 ||
        Effect(out, 2).type != SC_SESSION_EFFECT_NOTIFY_CLOSED) return false;
    if (Apply(handle, SC_SESSION_EVENT_TRANSPORT_CLOSED, 41).written != 0) return false;
    return session::Free(handle) == SC_OK;
}

bool MutualTrace() {
    const std::array<std::uint8_t, 3> local{'p', 'a', 'd'};
    const std::array<std::uint8_t, 3> peer{'m', 'a', 'c'};
    session::Handle* handle = nullptr;
    if (session::New(51, 100, 60, SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED,
                     SC_SESSION_SIDE_RESPONDER, SC_SESSION_MEDIA_ROLE_RECEIVER,
                     local.data(), local.size(), &handle) != SC_OK) return false;
    auto out = Apply(handle, SC_SESSION_EVENT_START, 51);
    const auto open = Effect(out, 0).operation;
    Apply(handle, SC_SESSION_EVENT_TRANSPORT_OPENED, 51, open);
    if (session::ObserveRecordVersion(handle, 1, &out) != SC_OK || out.written != 0) return false;
    out = Apply(handle, SC_SESSION_EVENT_PEER_HELLO, 51, 0, 0, 0, 0, false, 0, 1,
                peer.data(), peer.size());
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_LOAD_CREDENTIAL) return false;
    out = Apply(handle, SC_SESSION_EVENT_CREDENTIAL_LOADED, 51, Effect(out, 0).operation, 71,
                0, 0, false, SC_SESSION_CREDENTIAL_PRESENT);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_GENERATE_CHALLENGE)
        return false;
    out = Apply(handle, SC_SESSION_EVENT_CHALLENGE_GENERATED, 51, Effect(out, 0).operation, 72);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_SEND_HELLO_ACK) return false;
    out = Apply(handle, SC_SESSION_EVENT_PEER_AUTH, 51, 0, 73, 74);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_VERIFY_PEER_PROOF)
        return false;
    out = Apply(handle, SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 51, Effect(out, 0).operation,
                0, 0, 0, true);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_CLAIM_ADMISSION) return false;
    return session::Free(handle) == SC_OK;
}

bool InitiatorTrace() {
    const std::array<std::uint8_t, 3> local{'m', 'a', 'c'};
    const std::array<std::uint8_t, 3> peer{'p', 'a', 'd'};
    session::Handle* handle = nullptr;
    if (session::New(61, 300, 60, SC_SESSION_ORIGIN_TRUSTED_LOCAL,
                     SC_SESSION_SIDE_INITIATOR, SC_SESSION_MEDIA_ROLE_HOST,
                     local.data(), local.size(), &handle) != SC_OK) return false;
    auto out = Apply(handle, SC_SESSION_EVENT_START, 61);
    if (out.written != 2 || Effect(out, 0).type != SC_SESSION_EFFECT_OPEN_TRANSPORT ||
        Effect(out, 1).type != SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER) return false;
    const auto timer = Effect(out, 1).timer_token;
    out = Apply(handle, SC_SESSION_EVENT_TRANSPORT_OPENED, 61, Effect(out, 0).operation);
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_SEND_HELLO ||
        Effect(out, 0).media_role != SC_SESSION_MEDIA_ROLE_HOST) return false;
    out = Apply(handle, SC_SESSION_EVENT_PEER_HELLO_ACK, 61, 0, 0, 0, 0,
                false, 0, 0, peer.data(), peer.size());
    if (out.written != 1 || Effect(out, 0).type != SC_SESSION_EFFECT_COMMIT_CAPABILITIES)
        return false;
    out = Apply(handle, SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 61,
                Effect(out, 0).operation, 0, 0, 0, true);
    if (out.written != 2 || Effect(out, 0).type != SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER ||
        Effect(out, 0).timer_token != timer || Effect(out, 1).type != SC_SESSION_EFFECT_NOTIFY_READY)
        return false;
    ScSecureConnectionSnapshotV1 snapshot{};
    if (session::Snapshot(handle, &snapshot) != SC_OK ||
        snapshot.session_phase != SC_SESSION_PHASE_READY) return false;
    return session::Free(handle) == SC_OK;
}

std::vector<std::uint8_t> Frame(const char* payload) {
    const std::string value(payload);
    std::vector<std::uint8_t> output(6 + value.size());
    output[0] = 0; // CONTROL channel
    output[1] = 0; // no outer flags
    const auto length = static_cast<std::uint32_t>(value.size());
    output[2] = static_cast<std::uint8_t>(length);
    output[3] = static_cast<std::uint8_t>(length >> 8);
    output[4] = static_cast<std::uint8_t>(length >> 16);
    output[5] = static_cast<std::uint8_t>(length >> 24);
    std::memcpy(output.data() + 6, value.data(), value.size());
    return output;
}

bool CoalescedPushTrace() {
    const std::array<std::uint8_t, 3> local{'p', 'a', 'd'};
    session::Handle* handle = nullptr;
    if (session::New(71, 400, 60, SC_SESSION_ORIGIN_TRUSTED_LOCAL,
                     SC_SESSION_SIDE_RESPONDER, SC_SESSION_MEDIA_ROLE_RECEIVER,
                     local.data(), local.size(), &handle) != SC_OK) return false;

    const auto first = Frame("{\"type\":\"text\",\"text\":\"first\"}");
    const auto second = Frame("{\"type\":\"text\",\"text\":\"second\"}");
    std::vector<std::uint8_t> coalesced = first;
    coalesced.insert(coalesced.end(), second.begin(), second.end());
    std::vector<session::InboundFrame> output;
    const auto first_status = session::Push(handle, coalesced.data(), coalesced.size(), &output);
    if (first_status != SC_OK || output.size() != 1 ||
        std::string(output[0].payload.begin(), output[0].payload.end()) !=
            "{\"type\":\"text\",\"text\":\"first\"}") {
        session::Free(handle);
        return false;
    }
    const auto second_status = session::Push(handle, nullptr, 0, &output);
    const bool passed = second_status == SC_OK && output.size() == 1 &&
        std::string(output[0].payload.begin(), output[0].payload.end()) ==
            "{\"type\":\"text\",\"text\":\"second\"}";
    session::Free(handle);
    return passed;
}

}  // namespace

int main() {
    if (!TrustedTrace()) return 1;
    if (!MutualTrace()) return 2;
    if (!InitiatorTrace()) return 3;
    if (!CoalescedPushTrace()) return 4;
    return 0;
}
