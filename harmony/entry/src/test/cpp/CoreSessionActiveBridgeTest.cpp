#include "CoreSessionActiveBridge.h"

#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>

namespace {

constexpr uint64_t kGeneration = 42;
constexpr const char* kLocal = "22222222-2222-4222-8222-222222222222";
constexpr const char* kPeer = "11111111-1111-4111-8111-111111111111";
int failures = 0;

void Check(bool condition, const char* name) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", name);
        ++failures;
    }
}

ScSessionPeerIdentityV1 Identity(const char* value) {
    ScSessionPeerIdentityV1 identity{};
    identity.length = static_cast<uint32_t>(std::strlen(value));
    std::memcpy(identity.bytes, value, identity.length);
    return identity;
}

ScSessionConfigV1 Config(uint32_t origin, uint64_t first_operation) {
    ScSessionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.generation = kGeneration;
    config.first_operation_id = first_operation;
    config.local_enrollment_key = 1;
    config.side = SC_SESSION_SIDE_RESPONDER;
    config.media_role = SC_SESSION_MEDIA_ROLE_RECEIVER;
    config.origin = origin;
    config.local_identity = Identity(kLocal);
    return config;
}

ScSessionEventV1 Event(uint32_t type) {
    ScSessionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.presence = SC_SESSION_FIELD_GENERATION;
    event.generation = kGeneration;
    return event;
}

ScSessionEventV1 OperationEvent(uint32_t type, uint64_t operation) {
    auto event = Event(type);
    event.presence |= SC_SESSION_FIELD_OPERATION;
    event.operation = operation;
    return event;
}

struct Batch {
    std::array<ScSessionEffectV1, SC_SESSION_MAX_EFFECTS_V1> values{};
    uint32_t count = 0;
};

Batch Apply(superconnect::session::SessionOwner& owner, const ScSessionEventV1& event) {
    Batch batch;
    Check(owner.Apply(event, batch.values.data(), batch.values.size(), &batch.count) == SC_OK,
          "session apply status");
    return batch;
}

void Expect(const Batch& batch, uint32_t index, uint32_t type, const char* name) {
    Check(index < batch.count && batch.values[index].type == type, name);
}

void Open(superconnect::session::SessionOwner& owner, uint64_t first_operation) {
    const Batch start = Apply(owner, Event(SC_SESSION_EVENT_START));
    Check(start.count == 2, "start emits transport and timer");
    Expect(start, 0, SC_SESSION_EFFECT_OPEN_TRANSPORT, "open transport effect");
    Expect(start, 1, SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER, "arm timer effect");
    Check(start.values[0].operation == first_operation, "first operation preserved");
    Check(Apply(owner, OperationEvent(SC_SESSION_EVENT_TRANSPORT_OPENED, first_operation)).count == 0,
          "responder waits for hello");
}

ScSessionEventV1 PeerHello(bool auth, bool enrollment_key) {
    auto hello = Event(SC_SESSION_EVENT_PEER_HELLO);
    hello.presence |= SC_SESSION_FIELD_IDENTITY;
    hello.peer_identity = Identity(kPeer);
    if (auth) {
        hello.presence |= SC_SESSION_FIELD_AUTH_VERSION;
        hello.auth_version = 1;
    }
    if (enrollment_key) {
        hello.presence |= SC_SESSION_FIELD_PEER_ENROLLMENT_KEY;
        hello.peer_enrollment_key = 90;
    }
    return hello;
}

void FinishCapability(superconnect::session::SessionOwner& owner, uint64_t operation) {
    auto committed = OperationEvent(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, operation);
    committed.success = 1;
    const Batch ready = Apply(owner, committed);
    Check(ready.count == 2, "commit cancels timer and becomes ready");
    Expect(ready, 0, SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER, "cancel timer");
    Expect(ready, 1, SC_SESSION_EFFECT_NOTIFY_READY, "ready once");
    Check(Apply(owner, committed).count == 0, "duplicate capability completion is idempotent");
    const Batch streaming = Apply(owner, Event(SC_SESSION_EVENT_STREAMING_STARTED));
    Expect(streaming, 0, SC_SESSION_EFFECT_NOTIFY_STREAMING, "streaming once");
    Check(Apply(owner, Event(SC_SESSION_EVENT_STREAMING_STARTED)).count == 0,
          "duplicate streaming is idempotent");
}

void TestTrustedLocal() {
    superconnect::session::SessionOwner owner(Config(SC_SESSION_ORIGIN_TRUSTED_LOCAL, 100));
    Check(owner.IsOpen(), "trusted owner opened");
    Open(owner, 100);
    const Batch claim = Apply(owner, PeerHello(false, false));
    Expect(claim, 0, SC_SESSION_EFFECT_CLAIM_ADMISSION, "trusted claims admission");
    auto claimed = OperationEvent(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 102);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    const Batch ack = Apply(owner, claimed);
    Expect(ack, 0, SC_SESSION_EFFECT_SUBMIT_FINAL_HELLO_ACK, "trusted final hello ack");
    auto submitted = OperationEvent(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 103);
    submitted.success = 1;
    const Batch commit = Apply(owner, submitted);
    Expect(commit, 0, SC_SESSION_EFFECT_COMMIT_CAPABILITIES, "trusted capability commit");
    FinishCapability(owner, 104);

    auto stale = Event(SC_SESSION_EVENT_CLOSE_REQUESTED);
    stale.generation += 1;
    Check(Apply(owner, stale).count == 0, "stale generation ignored");
    const Batch close = Apply(owner, Event(SC_SESSION_EVENT_CLOSE_REQUESTED));
    Check(close.count == 2, "close releases admission and transport");
    Expect(close, 0, SC_SESSION_EFFECT_RELEASE_ADMISSION, "release admission");
    Expect(close, 1, SC_SESSION_EFFECT_CLOSE_TRANSPORT, "close transport");
    Expect(Apply(owner, Event(SC_SESSION_EVENT_TRANSPORT_CLOSED)), 0,
           SC_SESSION_EFFECT_NOTIFY_CLOSED, "closed once");
}

void TestKnownSecret() {
    superconnect::session::SessionOwner owner(
        Config(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED, 100));
    Open(owner, 100);
    Expect(Apply(owner, PeerHello(true, false)), 0, SC_SESSION_EFFECT_LOAD_CREDENTIAL,
           "known secret load");
    auto loaded = OperationEvent(SC_SESSION_EVENT_CREDENTIAL_LOADED, 102);
    loaded.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    loaded.presence |= SC_SESSION_FIELD_CREDENTIAL;
    loaded.credential = 70;
    Expect(Apply(owner, loaded), 0, SC_SESSION_EFFECT_GENERATE_CHALLENGE,
           "known secret challenge");
    auto generated = OperationEvent(SC_SESSION_EVENT_CHALLENGE_GENERATED, 103);
    generated.presence |= SC_SESSION_FIELD_CHALLENGE;
    generated.challenge = 80;
    Expect(Apply(owner, generated), 0, SC_SESSION_EFFECT_SEND_HELLO_ACK,
           "known secret hello ack");
    auto auth = Event(SC_SESSION_EVENT_PEER_AUTH);
    auth.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_PEER_CHALLENGE;
    auth.proof = 81;
    auth.peer_challenge = 82;
    Expect(Apply(owner, auth), 0, SC_SESSION_EFFECT_VERIFY_PEER_PROOF,
           "known secret verify");
    auto verified = OperationEvent(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 104);
    verified.valid = 1;
    Expect(Apply(owner, verified), 0, SC_SESSION_EFFECT_CLAIM_ADMISSION,
           "known secret claim");
    auto claimed = OperationEvent(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 105);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 900;
    Expect(Apply(owner, claimed), 0, SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF,
           "known secret mutual proof");
    auto created = OperationEvent(SC_SESSION_EVENT_MUTUAL_PROOF_CREATED, 106);
    created.presence |= SC_SESSION_FIELD_PROOF;
    created.proof = 83;
    Expect(Apply(owner, created), 0, SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK,
           "known secret final auth ack");
    auto submitted = OperationEvent(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 107);
    submitted.success = 1;
    Expect(Apply(owner, submitted), 0, SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
           "known secret capability commit");
    FinishCapability(owner, 108);
}

void TestEnrollmentAndMismatch() {
    superconnect::session::SessionOwner owner(
        Config(SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED, 200));
    Open(owner, 200);
    Expect(Apply(owner, PeerHello(true, true)), 0, SC_SESSION_EFFECT_LOAD_CREDENTIAL,
           "enrollment load");
    auto missing = OperationEvent(SC_SESSION_EVENT_CREDENTIAL_LOADED, 202);
    missing.credential_state = SC_SESSION_CREDENTIAL_MISSING;
    Expect(Apply(owner, missing), 0, SC_SESSION_EFFECT_REQUEST_ENROLLMENT_APPROVAL,
           "enrollment approval");
    auto approved = OperationEvent(SC_SESSION_EVENT_ENROLLMENT_APPROVED, 203);
    approved.approved = 1;
    Expect(Apply(owner, approved), 0, SC_SESSION_EFFECT_PREPARE_ENROLLMENT,
           "enrollment prepare");
    auto prepared = OperationEvent(SC_SESSION_EVENT_ENROLLMENT_PREPARED, 204);
    prepared.presence |= SC_SESSION_FIELD_CANDIDATE_CREDENTIAL |
        SC_SESSION_FIELD_CHALLENGE | SC_SESSION_FIELD_ENVELOPE;
    prepared.candidate_credential = 70;
    prepared.challenge = 80;
    prepared.envelope = 84;
    const Batch outbound = Apply(owner, prepared);
    Check(outbound.count == 2, "enrollment emits ack and envelope");
    Expect(outbound, 0, SC_SESSION_EFFECT_SEND_HELLO_ACK, "enrollment hello ack");
    Expect(outbound, 1, SC_SESSION_EFFECT_SEND_ENROLLMENT, "enrollment envelope");

    auto auth = Event(SC_SESSION_EVENT_PEER_AUTH);
    auth.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_PEER_CHALLENGE;
    auth.proof = 81;
    auth.peer_challenge = 82;
    Expect(Apply(owner, auth), 0, SC_SESSION_EFFECT_VERIFY_PEER_PROOF,
           "enrollment verify");
    auto verified = OperationEvent(SC_SESSION_EVENT_PEER_PROOF_VERIFIED, 205);
    verified.valid = 1;
    Expect(Apply(owner, verified), 0, SC_SESSION_EFFECT_CLAIM_ADMISSION,
           "enrollment claim");
    auto claimed = OperationEvent(SC_SESSION_EVENT_ADMISSION_CLAIM_SUCCEEDED, 206);
    claimed.presence |= SC_SESSION_FIELD_ADMISSION_CLAIM;
    claimed.admission_claim = 901;
    Expect(Apply(owner, claimed), 0, SC_SESSION_EFFECT_WRITE_CREDENTIAL,
           "enrollment credential commit");
    auto written = OperationEvent(SC_SESSION_EVENT_CREDENTIAL_WRITE_COMPLETED, 207);
    written.success = 1;
    Expect(Apply(owner, written), 0, SC_SESSION_EFFECT_CREATE_MUTUAL_PROOF,
           "enrollment mutual proof");
    auto created = OperationEvent(SC_SESSION_EVENT_MUTUAL_PROOF_CREATED, 208);
    created.presence |= SC_SESSION_FIELD_PROOF;
    created.proof = 83;
    Expect(Apply(owner, created), 0, SC_SESSION_EFFECT_SUBMIT_FINAL_AUTH_ACK,
           "enrollment final ack");
    auto submitted = OperationEvent(SC_SESSION_EVENT_FINAL_ACK_SUBMITTED, 209);
    submitted.success = 1;
    Expect(Apply(owner, submitted), 0, SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
           "enrollment capability commit");
    auto mismatch = OperationEvent(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 210);
    mismatch.success = 0;
    const Batch fatal = Apply(owner, mismatch);
    Expect(fatal, fatal.count - 1, SC_SESSION_EFFECT_NOTIFY_FATAL,
           "role mismatch is fatal through capability result");
    Check(owner.Snapshot().phase == SC_SESSION_PHASE_FATAL, "mismatch terminal phase");
}

} // namespace

int main() {
    Check(sc_harmony_session_active_marker_v1() == SC_API_VERSION_V1,
          "active session ABI marker");
    TestTrustedLocal();
    TestKnownSecret();
    TestEnrollmentAndMismatch();
    if (failures == 0) std::puts("PASS: Harmony active Rust session bridge");
    return failures == 0 ? 0 : 1;
}
