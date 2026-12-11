#include "CoreWireActiveBridge.h"
#include "superconnect_secure_connection.h"

#include <array>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

namespace {

constexpr std::uint64_t kGeneration = 41;
constexpr std::uint64_t kFirstOperation = 100;
constexpr char kLocal[] = "22222222-2222-4222-8222-222222222222";
constexpr char kPeer[] = "11111111-1111-4111-8111-111111111111";
int failures = 0;

void Check(bool condition, const char* name) {
    if (!condition) {
        std::fprintf(stderr, "FAIL: %s\n", name);
        ++failures;
    }
}

ScSessionPeerIdentityV1 Identity(const char* value) {
    ScSessionPeerIdentityV1 identity{};
    identity.length = static_cast<std::uint32_t>(std::strlen(value));
    std::memcpy(identity.bytes, value, identity.length);
    return identity;
}

ScSecureConnectionV1* NewSource() {
    ScSecureConnectionConfigV1 config{};
    config.struct_size = sizeof(config);
    config.api_version = SC_API_VERSION_V1;
    config.session.struct_size = sizeof(config.session);
    config.session.api_version = SC_API_VERSION_V1;
    config.session.generation = kGeneration;
    config.session.first_operation_id = kFirstOperation;
    config.session.local_enrollment_key = 1;
    config.session.side = SC_SESSION_SIDE_INITIATOR;
    config.session.media_role = SC_SESSION_MEDIA_ROLE_HOST;
    config.session.origin = SC_SESSION_ORIGIN_MUTUAL_AUTHENTICATION_REQUIRED;
    config.session.local_identity = Identity(kLocal);
    ScSecureConnectionV1* connection = nullptr;
    Check(sc_secure_connection_new_v1(&config, &connection) == SC_OK && connection != nullptr,
          "initiator host secure connection opens");
    return connection;
}

ScSessionEventV1 Event(std::uint32_t type) {
    ScSessionEventV1 event{};
    event.struct_size = sizeof(event);
    event.api_version = SC_API_VERSION_V1;
    event.type = type;
    event.presence = SC_SESSION_FIELD_GENERATION;
    event.generation = kGeneration;
    return event;
}

ScSessionEventV1 OperationEvent(std::uint32_t type, std::uint64_t operation) {
    ScSessionEventV1 event = Event(type);
    event.presence |= SC_SESSION_FIELD_OPERATION;
    event.operation = operation;
    return event;
}

struct Effects {
    std::array<ScSecureConnectionEffectV1, SC_SECURE_CONNECTION_MAX_EFFECTS_V1> values{};
    std::size_t count = 0;
};

void Text(ScSessionHelloTextV1* output, const char* value) {
    output->length = static_cast<std::uint32_t>(std::strlen(value));
    std::memcpy(output->bytes, value, output->length);
}

Effects Drain(ScSecureConnectionV1* connection) {
    Effects output;
    while (output.count < output.values.size()) {
        ScSecureConnectionEffectV1& effect = output.values[output.count];
        effect.struct_size = sizeof(effect);
        effect.api_version = SC_API_VERSION_V1;
        const ScStatus status = sc_secure_connection_pop_effect_v1(connection, &effect);
        if (status == SC_NO_FRAME) return output;
        Check(status == SC_OK, "secure effect pop succeeds");
        if (status != SC_OK) return output;
        ++output.count;
    }
    Check(false, "secure effect bound not exceeded");
    return output;
}

void ExpectSession(const Effects& effects, std::size_t index, std::uint32_t type,
                   const char* name) {
    Check(index < effects.count && effects.values[index].type == SC_SECURE_CONNECTION_EFFECT_SESSION_V1 &&
              effects.values[index].session_effect.type == type,
          name);
}

void TestInitiatorHostPath() {
    ScSecureConnectionV1* connection = NewSource();
    if (connection == nullptr) return;

    ScSessionEventV1 start = Event(SC_SESSION_EVENT_START);
    Check(sc_secure_connection_apply_session_v1(connection, &start) == SC_OK,
          "Start accepted");
    Effects effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_OPEN_TRANSPORT, "Start opens transport");
    ExpectSession(effects, 1, SC_SESSION_EFFECT_ARM_HANDSHAKE_TIMER, "Start arms timer");

    ScSessionEventV1 opened = OperationEvent(SC_SESSION_EVENT_TRANSPORT_OPENED, kFirstOperation);
    Check(sc_secure_connection_apply_session_v1(connection, &opened) == SC_OK,
          "TransportOpened accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_SEND_HELLO, "initiator sends hello");
    Check(effects.count > 0 && effects.values[0].session_effect.media_role ==
              SC_SESSION_MEDIA_ROLE_HOST,
          "source hello keeps host role");

    Check(sc_secure_connection_observe_record_version_v1(connection, kGeneration, 1) == SC_OK,
          "peer record version observed before identity");
    ScSessionEventV1 hello = Event(SC_SESSION_EVENT_PEER_HELLO_ACK);
    hello.presence |= SC_SESSION_FIELD_IDENTITY | SC_SESSION_FIELD_AUTH_VERSION |
        SC_SESSION_FIELD_CHALLENGE;
    hello.peer_identity = Identity(kPeer);
    hello.auth_version = 1;
    hello.challenge = 72;
    Check(sc_secure_connection_apply_session_v1(connection, &hello) == SC_OK,
          "PeerHelloAck accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_LOAD_CREDENTIAL, "hello ack loads credential");

    ScSessionEventV1 loaded = OperationEvent(SC_SESSION_EVENT_CREDENTIAL_LOADED, 102);
    loaded.presence |= SC_SESSION_FIELD_CREDENTIAL;
    loaded.credential_state = SC_SESSION_CREDENTIAL_PRESENT;
    loaded.credential = 70;
    Check(sc_secure_connection_apply_session_v1(connection, &loaded) == SC_OK,
          "credential completion accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_CREATE_AUTH_PROOF,
                  "initiator creates AuthProof effect");
    ScSessionEventV1 proof = OperationEvent(SC_SESSION_EVENT_AUTH_PROOF_CREATED, 103);
    proof.presence |= SC_SESSION_FIELD_PROOF | SC_SESSION_FIELD_LOCAL_CHALLENGE;
    proof.proof = 71;
    proof.local_challenge = 73;
    Check(sc_secure_connection_apply_session_v1(connection, &proof) == SC_OK,
          "AuthProof completion accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_SEND_AUTH, "initiator sends Auth");

    ScSessionEventV1 peer_auth = Event(SC_SESSION_EVENT_PEER_AUTH_ACK);
    peer_auth.presence |= SC_SESSION_FIELD_PROOF;
    peer_auth.proof = 74;
    Check(sc_secure_connection_apply_session_v1(connection, &peer_auth) == SC_OK,
          "PeerAuthAck accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_VERIFY_MUTUAL_PROOF,
                  "initiator verifies mutual proof");

    ScSessionEventV1 verified = OperationEvent(SC_SESSION_EVENT_MUTUAL_PROOF_VERIFIED, 104);
    verified.valid = 1;
    Check(sc_secure_connection_apply_session_v1(connection, &verified) == SC_OK,
          "MutualProof verified");
    effects = Drain(connection);
    Check(effects.count == 1 &&
              effects.values[0].type == SC_SECURE_CONNECTION_EFFECT_PREPARE_RECORD_CONTEXT_V1,
          "authenticated path prepares SC-RECORD");
    Check(effects.count > 0 && effects.values[0].operation == 105,
          "record preparation operation is canonical");

    ScSecureRecordMaterialV1 material{};
    material.struct_size = sizeof(material);
    material.api_version = SC_API_VERSION_V1;
    material.generation = kGeneration;
    material.operation = 105;
    material.success = 1;
    for (std::size_t index = 0; index < sizeof(material.pair_secret); ++index) {
        material.pair_secret[index] = static_cast<std::uint8_t>(index + 1);
        material.responder_challenge[index] = static_cast<std::uint8_t>(index + 33);
        material.initiator_challenge[index] = static_cast<std::uint8_t>(index + 65);
    }
    Check(sc_secure_connection_record_material_prepared_v1(connection, &material) == SC_OK,
          "record material completion accepted");
    effects = Drain(connection);
    Check(effects.count == 1 &&
              effects.values[0].type == SC_SECURE_CONNECTION_EFFECT_ACTIVATE_RECORDS_V1,
          "record layer activates before capability");
    Check(sc_secure_connection_records_activated_v1(connection, kGeneration, 105, 1) == SC_OK,
          "record activation completion accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_COMMIT_CAPABILITIES,
                  "capability commit follows active records");

    ScSessionEventV1 committed = OperationEvent(SC_SESSION_EVENT_CAPABILITIES_COMMITTED, 105);
    committed.success = 1;
    Check(sc_secure_connection_apply_session_v1(connection, &committed) == SC_OK,
          "capability completion accepted");
    effects = Drain(connection);
    ExpectSession(effects, 0, SC_SESSION_EFFECT_CANCEL_HANDSHAKE_TIMER,
                  "Ready cancels handshake timer");
    ExpectSession(effects, 1, SC_SESSION_EFFECT_NOTIFY_READY,
                  "canonical source reaches Ready");
    ScSecureConnectionSnapshotV1 snapshot{};
    snapshot.struct_size = sizeof(snapshot);
    snapshot.api_version = SC_API_VERSION_V1;
    Check(sc_secure_connection_snapshot_v1(connection, &snapshot) == SC_OK &&
              snapshot.session_phase == SC_SESSION_PHASE_READY && snapshot.records_active == 1,
          "source Ready has active records");
    Check(sc_secure_connection_free_v1(connection) == SC_OK, "source owner releases secure session");
}

void TestMacReceiverVideoMetadata() {
    const std::array<std::uint8_t, 5> access_unit = {0, 0, 0, 1, 0x65};
    std::vector<std::uint8_t> metadata;
    Check(superconnect::wire::EncodeVideoMeta(
              2, false, true, 17, 1234, 9, 41, &metadata) == SC_OK,
          "canonical v2 video metadata encodes");
    Check(metadata.size() == 24 && metadata[0] == 0x53 && metadata[1] == 0x4d &&
              metadata[2] == 2,
          "v2 metadata magic and version");
    std::vector<std::uint8_t> payload(metadata);
    payload.insert(payload.end(), access_unit.begin(), access_unit.end());
    superconnect::wire::VideoMetaDecode decoded{};
    Check(superconnect::wire::ParseVideoMeta(payload.data(), payload.size(), &decoded) == SC_OK,
          "Rust video metadata decode succeeds");
    Check(decoded.result == SC_VIDEO_META_VALID && decoded.wire_version == 2 &&
              !decoded.is_synthetic && decoded.is_keyframe && decoded.source_frame_id == 17 &&
              decoded.capture_time_ms == 1234 && decoded.access_unit_seq == 9 &&
              decoded.stream_epoch == 41 && decoded.payload_offset == 24,
          "decoded v2 identity is complete");
    Check(payload.size() > decoded.payload_offset &&
              payload[decoded.payload_offset] == 0 && payload[decoded.payload_offset + 1] == 0 &&
              payload[decoded.payload_offset + 2] == 0 && payload[decoded.payload_offset + 3] == 1,
          "Mac receiver sees Annex-B after metadata");
    Check(decoded.source_frame_id != 0 && decoded.access_unit_seq != 0 && decoded.stream_epoch != 0,
          "Mac receiver identity invariants are nonzero");
    std::vector<std::uint8_t> framed;
    Check(superconnect::wire::EncodeFrame(1, 1, payload.data(), payload.size(), &framed) == SC_OK,
          "canonical VIDEO frame wraps metadata and AU");
    superconnect::wire::FrameDecoder decoder;
    std::vector<superconnect::wire::DecodedFrame> frames;
    Check(decoder.Push(framed.data(), framed.size(), &frames) == SC_OK && frames.size() == 1 &&
              frames[0].channel == 1 && (frames[0].flags & 1) != 0,
          "VIDEO frame preserves keyframe outer flag");
    superconnect::wire::VideoMetaDecode framed_decoded{};
    Check(frames.size() == 1 &&
              superconnect::wire::ParseVideoMeta(frames[0].payload.data(), frames[0].payload.size(),
              &framed_decoded) == SC_OK &&
              ((frames[0].flags & 1) != 0) == framed_decoded.is_keyframe,
          "Mac receiver keyframe flag matches Rust metadata");
    std::vector<std::uint8_t> mismatch;
    Check(superconnect::wire::EncodeVideoMeta(
              2, false, false, 17, 1234, 10, 41, &mismatch) == SC_OK,
          "second canonical metadata encodes");
    superconnect::wire::VideoMetaDecode mismatch_decoded{};
    Check(superconnect::wire::ParseVideoMeta(mismatch.data(), mismatch.size(), &mismatch_decoded) == SC_OK &&
              !mismatch_decoded.is_keyframe,
          "keyframe fact is encoded by Rust metadata");
    std::puts("PASS: Rust v2 video metadata roundtrip version=2 keyframe=1 sourceFrame=17 "
              "accessUnit=9 streamEpoch=41 payloadOffset=24 Mac-AU=Annex-B");
}

void TestCanonicalSourceHello() {
    ScSessionHelloWireV1 hello{};
    hello.struct_size = sizeof(hello);
    hello.api_version = SC_API_VERSION_V1;
    hello.kind = SC_SESSION_HELLO_KIND_HELLO_V1;
    hello.supported_roles = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    hello.protocol_version = 2;
    hello.auth_version = 1;
    hello.record_version = 1;
    hello.capability_version = 1;
    hello.capability_intent_version = 2;
    hello.frame_meta_version = 2;
    hello.desired_role = SC_SESSION_HELLO_ROLE_SOURCE_V1;
    hello.codecs = SC_SESSION_HELLO_CODEC_H264_V1;
    hello.caps_presence = 0;
    hello.presence = SC_SESSION_HELLO_FIELD_CAPS_V1 |
        SC_SESSION_HELLO_FIELD_ENROLLMENT_KEY_V1;
    Text(&hello.legacy_role, "host");
    Text(&hello.peer_id, kLocal);
    Text(&hello.platform, "harmonyos");
    Text(&hello.device_name, "Harmony");
    Text(&hello.app_version, "1.0.0");
    hello.enrollment_key[0] = 4;
    for (std::size_t index = 1; index < sizeof(hello.enrollment_key); ++index) {
        hello.enrollment_key[index] = static_cast<std::uint8_t>(index);
    }
    std::size_t needed = 0;
    Check(sc_session_hello_wire_encode_v1(&hello, nullptr, 0, &needed) == SC_BUFFER_TOO_SMALL &&
              needed > 0,
          "canonical source hello encode query");
    std::vector<std::uint8_t> wire(needed);
    Check(sc_session_hello_wire_encode_v1(&hello, wire.data(), wire.size(), &needed) == SC_OK,
          "canonical source hello encodes");
    ScSessionHelloWireV1 decoded{};
    decoded.struct_size = sizeof(decoded);
    decoded.api_version = SC_API_VERSION_V1;
    Check(sc_session_hello_wire_decode_v1(wire.data(), wire.size(), &decoded) == SC_OK &&
              decoded.desired_role == SC_SESSION_HELLO_ROLE_SOURCE_V1 &&
              decoded.supported_roles == SC_SESSION_HELLO_ROLE_SOURCE_V1 &&
              decoded.frame_meta_version == 2,
          "receiver accepts source hello role and v2 metadata");
    hello.desired_role = SC_SESSION_HELLO_ROLE_RECEIVER_V1;
    std::size_t rejected_needed = 0;
    Check(sc_session_hello_wire_encode_v1(&hello, nullptr, 0, &rejected_needed) ==
              SC_INVALID_ARGUMENT,
          "receiver desired role is rejected for source hello");
}

} // namespace

int main() {
    TestCanonicalSourceHello();
    TestMacReceiverVideoMetadata();
    TestInitiatorHostPath();
    if (failures == 0) std::puts("PASS: Harmony canonical initiator host Auth-Record-Capability-Ready trace");
    return failures == 0 ? 0 : 1;
}
