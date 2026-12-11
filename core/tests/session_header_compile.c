#include "superconnect_session.h"
#include "superconnect_control_envelope.h"

#include <stddef.h>

#if defined(__cplusplus)
#define SC_SESSION_STATIC_ASSERT(condition, message) static_assert(condition, message)
#define SC_SESSION_ALIGNOF(type) alignof(type)
#else
#define SC_SESSION_STATIC_ASSERT(condition, message) _Static_assert(condition, message)
#define SC_SESSION_ALIGNOF(type) _Alignof(type)
#endif

SC_SESSION_STATIC_ASSERT(SC_SESSION_MAX_EFFECTS_V1 == 8, "bounded session effects");
SC_SESSION_STATIC_ASSERT(SC_SESSION_MAX_PEER_IDENTITY_BYTES_V1 == 128, "peer identity bound");
SC_SESSION_STATIC_ASSERT(sizeof(ScSessionPeerIdentityV1) == 132, "identity stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionPeerIdentityV1, length) == 0, "identity length");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionPeerIdentityV1, bytes) == 4, "identity bytes");

SC_SESSION_STATIC_ASSERT(sizeof(ScSessionConfigV1) == 192, "config stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionConfigV1, struct_size) == 0, "config prefix");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionConfigV1, api_version) == 4, "config version");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionConfigV1, generation) == 8, "config generation");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionConfigV1, local_identity) == 48, "config identity");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionConfigV1, reserved2) == 184, "config tail");

SC_SESSION_STATIC_ASSERT(sizeof(ScSessionEventV1) == 280, "event stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, type) == 8, "event type");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, presence) == 16, "event presence");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, generation) == 24, "event generation");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, auth_version) == 128, "event auth version");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, peer_identity) == 136, "event identity");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEventV1, reserved2) == 272, "event tail");

SC_SESSION_STATIC_ASSERT(sizeof(ScSessionEffectV1) == 280, "effect stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, type) == 8, "effect type");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, fatal_reason) == 12, "effect fatal");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, presence) == 16, "effect presence");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, generation) == 24, "effect generation");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, identity) == 136, "effect identity");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionEffectV1, reserved2) == 272, "effect tail");

SC_SESSION_STATIC_ASSERT(sizeof(ScSessionSnapshotV1) == 208, "snapshot stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionSnapshotV1, generation) == 8, "snapshot generation");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionSnapshotV1, phase) == 32, "snapshot phase");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionSnapshotV1, local_identity) == 64, "snapshot identity");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionSnapshotV1, reserved2) == 200, "snapshot tail");
SC_SESSION_STATIC_ASSERT(sizeof(ScSessionControlWireV1) == 56, "control wire stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionControlWireV1, kind) == 8, "control kind");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionControlWireV1, sequence) == 16, "control sequence");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionControlWireV1, reserved) == 48, "control tail");
SC_SESSION_STATIC_ASSERT(sizeof(ScControlEnvelopeV1) == 64, "control envelope stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScControlEnvelopeV1, generation) == 16, "envelope generation");
SC_SESSION_STATIC_ASSERT(offsetof(ScControlEnvelopeV1, detail) == 48, "envelope detail");
SC_SESSION_STATIC_ASSERT(sizeof(ScControlCapsUpdateV1) == 64, "control caps stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScControlCapsUpdateV1, scale) == 40, "control caps scale");
SC_SESSION_STATIC_ASSERT(sizeof(ScSessionHelloTextV1) == 132, "hello text stable size");
SC_SESSION_STATIC_ASSERT(sizeof(ScSessionHelloWireV1) == 1008, "hello wire stable size");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionHelloWireV1, presence) == 16, "hello presence");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionHelloWireV1, legacy_role) == 104, "hello text start");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionHelloWireV1, pairing_token) == 764, "pairing token");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionHelloWireV1, enrollment_key) == 896, "hello key");
SC_SESSION_STATIC_ASSERT(offsetof(ScSessionHelloWireV1, reserved2) == 1000, "hello tail");

#if UINTPTR_MAX == UINT64_MAX || (UINTPTR_MAX == UINT32_MAX && defined(_WIN32))
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionConfigV1) == 8, "config alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionEventV1) == 8, "event alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionEffectV1) == 8, "effect alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionSnapshotV1) == 8, "snapshot alignment");
#elif UINTPTR_MAX == UINT32_MAX
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionConfigV1) == 4, "config alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionEventV1) == 4, "event alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionEffectV1) == 4, "effect alignment");
SC_SESSION_STATIC_ASSERT(SC_SESSION_ALIGNOF(ScSessionSnapshotV1) == 4, "snapshot alignment");
#else
#error "unsupported pointer width"
#endif

static ScStatus (*const session_new_v1)(const ScSessionConfigV1*, ScSessionV1**) =
    sc_session_new_v1;
static ScStatus (*const session_free_v1)(ScSessionV1*) = sc_session_free_v1;
static ScStatus (*const session_apply_v1)(
    ScSessionV1*,
    const ScSessionEventV1*,
    ScSessionEffectV1*,
    uint32_t,
    uint32_t*,
    uint32_t*) = sc_session_apply_v1;
static ScStatus (*const session_snapshot_v1)(const ScSessionV1*, ScSessionSnapshotV1*) =
    sc_session_snapshot_v1;
static ScStatus (*const session_control_encode_v1)(
    const ScSessionControlWireV1*, uint8_t*, size_t, size_t*) =
    sc_session_control_wire_encode_v1;
static ScStatus (*const session_control_decode_v1)(
    const uint8_t*, size_t, ScSessionControlWireV1*) =
    sc_session_control_wire_decode_v1;
static ScStatus (*const session_hello_encode_v1)(
    const ScSessionHelloWireV1*, uint8_t*, size_t, size_t*) =
    sc_session_hello_wire_encode_v1;
static ScStatus (*const session_hello_decode_v1)(
    const uint8_t*, size_t, ScSessionHelloWireV1*) =
    sc_session_hello_wire_decode_v1;
static ScStatus (*const control_envelope_decode_v1)(
    const uint8_t*, size_t, ScControlEnvelopeV1*) = sc_control_envelope_decode_v1;
static ScStatus (*const control_envelope_claim_kind_v1)(
    const uint8_t*, size_t, uint32_t*) = sc_control_envelope_claim_kind_v1;
static ScStatus (*const control_caps_encode_v1)(
    const ScControlCapsUpdateV1*, uint8_t*, size_t, size_t*) =
    sc_control_caps_update_wire_encode_v1;
static ScStatus (*const control_caps_decode_v1)(
    const uint8_t*, size_t, ScControlCapsUpdateV1*) = sc_control_caps_update_wire_decode_v1;
static ScStatus (*const control_text_encode_v1)(
    const uint8_t*, size_t, uint8_t*, size_t, size_t*) = sc_control_text_wire_encode_v1;
static ScStatus (*const control_text_decode_v1)(
    const uint8_t*, size_t, uint8_t*, size_t, size_t*) = sc_control_text_wire_decode_v1;
static ScStatus (*const control_error_encode_v1)(
    uint32_t, uint8_t*, size_t, size_t*) = sc_control_error_wire_encode_v1;
static ScStatus (*const control_session_fatal_error_encode_v1)(
    uint32_t, uint8_t*, size_t, size_t*) = sc_control_session_fatal_error_wire_encode_v1;
static ScStatus (*const control_udp_aux_encode_v1)(
    uint32_t, uint64_t, uint8_t*, size_t, size_t*) = sc_control_udp_aux_wire_encode_v1;
static ScStatus (*const control_anchor_accepted_encode_v1)(
    uint64_t, uint32_t, uint8_t*, size_t, size_t*) =
    sc_control_aux_anchor_accepted_wire_encode_v1;
static ScStatus (*const control_video_epoch_encode_v1)(
    uint32_t, uint32_t, uint8_t*, size_t, size_t*) = sc_control_video_epoch_wire_encode_v1;

int main(void) {
    return session_new_v1 == NULL || session_free_v1 == NULL
        || session_apply_v1 == NULL || session_snapshot_v1 == NULL
        || session_control_encode_v1 == NULL || session_control_decode_v1 == NULL
        || session_hello_encode_v1 == NULL || session_hello_decode_v1 == NULL
        || control_envelope_decode_v1 == NULL || control_envelope_claim_kind_v1 == NULL
        || control_caps_encode_v1 == NULL
        || control_caps_decode_v1 == NULL || control_text_encode_v1 == NULL
        || control_text_decode_v1 == NULL || control_error_encode_v1 == NULL
        || control_session_fatal_error_encode_v1 == NULL || control_udp_aux_encode_v1 == NULL
        || control_anchor_accepted_encode_v1 == NULL || control_video_epoch_encode_v1 == NULL;
}

#undef SC_SESSION_STATIC_ASSERT
#undef SC_SESSION_ALIGNOF
